import Foundation

struct RestoreReport: Equatable, Sendable {
    var added = 0
    var unchanged = 0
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

    func discard() { try? FileManager.default.removeItem(at: folder) }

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

extension JournalStore {
    // The store stays on its actor throughout the write. Retain the dates
    // for a consistent snapshot and load just one day's content at a time.
    private func transferEntry(_ day: Day) throws -> JournalEntry {
        try Task.checkCancellation()
        guard let entry = try db.entry(day) else { throw JournalFailure.invalid }
        return entry
    }

    func backup(password: String, progress: Progress? = nil) throws -> TransferFile {
        guard session == nil else { throw JournalFailure.busy }
        let days = Array(try db.days().reversed())
        let result = try TransferFile(name: "日记-\(Day(.now)).diary")
        do {
            try DiaryBackup.write(count: days.count, media: media, password: password, to: result.file,
                                   progress: progress) { try transferEntry(days[$0]) }
            return result
        } catch {
            result.discard()
            throw error
        }
    }

    func restore(_ file: URL, password: String, progress: Progress? = nil) throws -> RestoreReport {
        guard session == nil else { throw JournalFailure.busy }
        beginTransfer()
        defer { endTransfer() }
        let scope = file.startAccessingSecurityScopedResource()
        defer { if scope { file.stopAccessingSecurityScopedResource() } }
        let stage = try TransferFile(name: "Records", directory: true)
        defer { stage.discard() }
        let staging = MediaVault(directory: stage.file, session: media.session)
        // Wait for the file provider before opening a write transaction.
        var coordinationError: NSError?
        var result: Result<RestoreReport, Error>?
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &coordinationError) { source in
            result = Result { try restoreContents(of: source, password: password, staging: staging, progress: progress) }
        }
        if let result { return try result.get() }
        if let coordinationError { throw coordinationError }
        throw JournalFailure.invalid
    }

    private func restoreContents(of source: URL, password: String, staging: MediaVault,
                                 progress: Progress?) throws -> RestoreReport {
        var report = RestoreReport()
        var created = [URL]()
        do {
            try db.transaction {
                // Keep only one decoded day at a time. Its rows stay private
                // to this transaction until the whole archive is verified.
                let files = try DiaryBackup.read(from: source, password: password, staging: staging, progress: progress) { entry in
                    try entry.validate()
                    guard !entry.isEmpty else { return false }
                    let current = try db.entry(entry.day)
                    if let current, !current.isEmpty {
                        if current.sameContent(as: entry) { report.unchanged += 1 }
                        else { report.conflicts.append(entry.day) }
                        return false
                    }
                    var restored = entry
                    restored.reinstating(over: current, at: .now)
                    try db.put(restored)
                    report.added += 1
                    return true
                }

                // Publish files only after authenticating the archive through its
                // final frame. A failure here rolls back the rows and new files.
                let fm = FileManager.default
                for from in files {
                    try Task.checkCancellation()
                    let to = media.directory.appendingPathComponent(from.lastPathComponent)
                    if fm.fileExists(atPath: to.path) {
                        guard try staging.digest(from) == media.digest(to) else { throw JournalFailure.invalid }
                    } else {
                        try fm.createDirectory(at: media.directory, withIntermediateDirectories: true)
                        try fm.moveItem(at: from, to: to)
                        created.append(to)
                    }
                }
                try Task.checkCancellation()
                try db.checkAccess()
            }
        } catch {
            for item in created { try? FileManager.default.removeItem(at: item) }
            throw error
        }
        if let progress { progress.completedUnitCount = progress.totalUnitCount }
        return report
    }

    func export(_ kind: ExportKind, days: Set<Day>, progress: Progress? = nil) throws -> TransferFile {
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
                                   progress: progress) { try transferEntry(selected[$0]) }
            case .text:
                try Data().write(to: result.file, options: [.withoutOverwriting, .completeFileProtection])
                let output = try FileHandle(forWritingTo: result.file)
                defer { try? output.close() }
                for day in selected {
                    try autoreleasepool {
                        let entry = try transferEntry(day)
                        if day != first { try output.write(contentsOf: Data("\n\n\n".utf8)) }
                        try output.write(contentsOf: Data(entry.presentation.utf8))
                    }
                    progress?.completedUnitCount += 1
                }
                try output.close()
            case .originals:
                for day in selected {
                    let entry = try transferEntry(day)
                    let files = entry.media
                    let part = progress?.transferPart(Int64(files.count) + 1)
                    var folder = result.file
                    if selected.count > 1 {
                        folder = folder.appending(path: day.description, directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                    }
                    try Data(entry.presentation.utf8).write(to: folder.appending(path: "日记.txt"),
                                                             options: [.withoutOverwriting, .completeFileProtection])
                    part?.completedUnitCount += 1
                    for (index, asset) in files.enumerated() {
                        // Untrusted original names can never select a different directory.
                        let suffix = (asset.fileName as NSString).pathExtension
                        let target = folder.appending(path: String(format: "%03d.", index + 1) + suffix)
                        try media.withInput(media.url(for: asset)) { size, read in
                            guard size > 0 else { throw JournalFailure.unavailableMedia }
                            try MediaVault(directory: folder).write(target, size: size,
                                progress: part?.transferPart(Int64(clamping: size)), read: read)
                        }
                    }
                }
            }
            try Task.checkCancellation()
            try db.checkAccess()
            progress?.completedUnitCount += 1
            return result
        } catch {
            result.discard()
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
