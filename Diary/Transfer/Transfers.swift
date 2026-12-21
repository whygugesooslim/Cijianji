import Foundation
import Synchronization

struct RestoreReport: Equatable, Sendable {
    var added = 0
    var unchanged = 0
    var repaired = 0
    var recoveryFingerprint: Data?
    var conflicts = [Day]()

    var message: String {
        var text = "补入 \(added) 天，跳过 \(unchanged) 天相同的日记。"
        if !conflicts.isEmpty {
            text += "\n以下 \(conflicts.count) 天有差异，保留本机原文。\n"
                + conflicts.prefix(8).map(\.description).joined(separator: "、")
                + (conflicts.count > 8 ? "…" : "")
        }
        return text
    }
}

enum ExportKind: String, CaseIterable, Identifiable, Sendable {
    case text = "纯文字"
    case originals = "文字和原始媒体"
    case pdf = "日记册 PDF"
    var id: Self { self }
}

/// Each picker owns a fresh directory, including when multiple exports have the same name.
struct TransferFile: Sendable {
    let file: URL
    private let folder: URL
    private static var scratch: URL { URL.temporaryDirectory.appending(path: "DiaryTransfer", directoryHint: .isDirectory) }

    init(name: String, directory: Bool = false) throws {
        folder = Self.scratch.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        file = folder.appending(path: name, directoryHint: directory ? .isDirectory : .notDirectory)
        try FileManager.default.createDirectory(at: directory ? file : folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
    }

    // File protection may prevent removal until the device unlocks. Keep
    // only the UUID folders already relinquished, never rescan live exports.
    private static let deferred = Mutex(Set<URL>())

    private static func remove(_ folder: URL) {
        do { try FileManager.default.removeItem(at: folder) }
        catch CocoaError.fileNoSuchFile { }
        catch { _ = deferred.withLock { $0.insert(folder) } }
    }

    static func retryDiscards() {
        let pending = deferred.withLock {
            let batch = $0
            $0 = []
            return batch
        }
        guard !pending.isEmpty else { return }
        Task.detached(priority: .utility) {
            for folder in pending { remove(folder) }
        }
    }

    func discard() { Self.remove(folder) }

    func discardInBackground() {
        Task.detached(priority: .utility) { discard() }
    }

    static func removeAbandoned() { _ = cleanAtLaunch }

    // Never sweep active recorders or uploads on a subsequent unlock.
    private static let cleanAtLaunch: Void = {
        #if os(iOS)
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath()
        let root = URL.temporaryDirectory.resolvingSymlinksInPath()
        guard root.lastPathComponent == "tmp", root.deletingLastPathComponent().path == home.path else { return }
        for folder in [scratch, MediaVault.scratch] {
            guard let info = try? fm.attributesOfItem(atPath: folder.path),
                  info[.type] as? FileAttributeType == .typeDirectory,
                  let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for item in files {
                guard let attrs = try? fm.attributesOfItem(atPath: item.path),
                      let type = attrs[.type] as? FileAttributeType else { continue }
                if folder == scratch {
                    guard type == .typeDirectory, UUID(uuidString: item.lastPathComponent) != nil else { continue }
                } else {
                    guard type == .typeRegular, item.pathExtension == "m4a",
                          UUID(uuidString: item.deletingPathExtension().lastPathComponent) != nil else { continue }
                }
                try? fm.removeItem(at: item)
            }
        }
        #endif
    }()
}

// A day or attachment occupies one parent unit. Large files report
// fractional progress as chunks are written, without a second size scan.
extension Progress {
    func transferPart(_ units: Int64) -> Progress {
        let part = Progress(totalUnitCount: units)
        addChild(part, withPendingUnitCount: 1)
        return part
    }
}

private func readArchive<T>(_ file: URL, _ body: (URL) throws -> T) throws -> T {
    try Task.checkCancellation()
    let scope = file.startAccessingSecurityScopedResource()
    defer { if scope { file.stopAccessingSecurityScopedResource() } }
    let coordinator = NSFileCoordinator()
    var failure: NSError?
    var result: Result<T, Error>?
    coordinator.coordinate(readingItemAt: file, options: .withoutChanges, error: &failure) { source in
        result = Result {
            try Task.checkCancellation()
            return try body(source)
        }
    }
    if let result { return try result.get() }
    if let failure { throw failure }
    throw JournalFailure.invalid
}

extension JournalStore {
    @concurrent nonisolated func verifyBackup(_ file: URL, password: String,
                                              progress: Progress? = nil) async throws -> BackupSummary {
        try readArchive(file) {
            try DiaryBackup.verify(from: $0, password: password, session: media.session, progress: progress)
        }
    }

    // The store stays on its actor throughout the write. Retain the dates
    // for a consistent snapshot and load just one day's content at a time.
    private func transferEntry(_ day: Day) throws -> JournalEntry {
        try Task.checkCancellation()
        guard let entry = try db.entry(day) else { throw JournalFailure.invalid }
        return entry
    }

    func backup(password: String, progress: Progress? = nil) throws -> TransferFile {
        try LibraryLog.backup.recordFailure {
            try requireMergedWriting()
            guard session == nil else { throw JournalFailure.busy }
            let days = Array(try db.days().reversed())
            let result = try TransferFile(name: "日记-\(Day(.now)).diary")
            do {
                try DiaryBackup.write(count: days.count, media: media, password: password, to: result.file,
                                       progress: progress) { index in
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

    func restore(_ file: URL, password: String, progress: Progress? = nil,
                 repairOnly: Bool = false) throws -> RestoreReport {
        try LibraryLog.restore.recordFailure {
            guard session == nil, !repairOnly || (canMaintainLibrary && !synchronizing) else { throw JournalFailure.busy }
            beginTransfer()
            defer { endTransfer() }
            let stage = try TransferFile(name: "Records", directory: true)
            defer { stage.discard() }
            let staging = MediaVault(directory: stage.file, session: media.session)
            return try readArchive(file) { source in
                try restoreContents(of: source, password: password, staging: staging, progress: progress, repairOnly: repairOnly)
            }
        }
    }

    private func restoreContents(of source: URL, password: String, staging: MediaVault,
                                 progress: Progress?, repairOnly: Bool) throws -> RestoreReport {
        var report = RestoreReport()
        var created = [URL]()
        try media.checkDirectory()
        // If a digest is already available locally, require it too. Never create an index
        // or contact a service just to check or repair a backup.
        let checkDigests = try repairOnly && db.query(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='sync_files'") == 1
        var expected = [String: Data]()
        func check() throws {
            if Task.isCancelled || progress?.isCancelled == true { throw CancellationError() }
            try db.checkAccess()
        }
        func perform() throws {
            let vault = media
            let select: ((String) throws -> Bool)? = repairOnly ? { try vault.isMissing($0) } : nil
            let files = try DiaryBackup.read(from: source, password: password, staging: staging,
                                             progress: progress, select: select, onVerified: {
                report.recoveryFingerprint = $0.recoveryFingerprint
            }) { entry in
                guard !entry.isEmpty else { return false }
                let current = try db.entry(entry.day)
                if let current, !current.isEmpty {
                    guard current.sameContent(as: entry) else {
                        report.conflicts.append(entry.day)
                        return false
                    }
                    report.unchanged += 1
                    if checkDigests {
                        for file in current.media where try vault.isMissing(file.fileName) {
                            expected[file.fileName] = try db.verified(file)?.proof.digest
                        }
                    }
                    return repairOnly
                }
                guard !repairOnly else { return false }
                var restored = entry
                restored.reinstating(over: current, at: .now)
                try db.put(restored)
                report.added += 1
                return true
            }

            // Only publish after the authenticated terminator AND physical EOF.
            let fm = FileManager.default
            for from in files {
                try check()
                let name = from.lastPathComponent
                let to = media.directory.appendingPathComponent(name)
                if try !media.isMissing(name) {
                    if repairOnly { continue }
                    guard try staging.digest(from) == media.digest(to) else { throw JournalFailure.invalid }
                } else {
                    if let digest = expected[name], try Data(staging.digest(from)) != digest {
                        throw JournalFailure.invalid
                    }
                    try fm.createDirectory(at: media.directory, withIntermediateDirectories: true)
                    try media.checkDirectory()
                    try fm.moveItem(at: from, to: to)
                    created.append(to)
                    if repairOnly { report.repaired += 1 }
                }
            }
            try check()
        }
        do {
            // Repair holds the store actor but never opens a database write transaction.
            if repairOnly { try perform() }
            else { try db.transaction(perform) }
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
                try media.withInput(media.url(for: asset)) { size, read in
                    guard size > 0 else { throw JournalFailure.unavailableMedia }
                    try output.write(target, size: size, progress: part?.transferPart(Int64(clamping: size))) { count in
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
        guard session == nil else { throw JournalFailure.busy }
        let selected = try db.days().reversed().filter(days.contains)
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
                            let label = block.kind == .audio ? "录音" : block.kind == .drawing ? "手绘" : "照片"
                            lines.append("〔\(label) \(String(format: "%03d.", number))\(suffix)〕")
                        }
                        if !block.caption.isEmpty { lines.append(block.caption) }
                    }
                }
                lines.append([p.signature, p.place].compactMap { $0 }.joined(separator: "　"))
                fragments.append(lines.joined(separator: "\n"))
            }
        }
        return fragments.joined(separator: "\n\n")
    }
}
