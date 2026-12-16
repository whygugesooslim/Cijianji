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

extension JournalStore {
    private func snapshot(_ selected: Set<Day>? = nil) throws -> [JournalEntry] {
        guard session == nil else { throw JournalFailure.busy }
        return try db.days().reversed().compactMap { day in
            try Task.checkCancellation()
            if let selected, !selected.contains(day) { return nil }
            guard let entry = try db.entry(day) else { throw JournalFailure.invalid }
            return entry
        }
    }

    func backup(password: String) throws -> TransferFile {
        let result = try TransferFile(name: "日记-\(Day(.now)).diary")
        do {
            try DiaryBackup.write(entries: snapshot(), media: media, password: password, to: result.file)
            return result
        } catch {
            result.discard()
            throw error
        }
    }

    func restore(_ file: URL, password: String) throws -> RestoreReport {
        guard session == nil else { throw JournalFailure.busy }
        let scope = file.startAccessingSecurityScopedResource()
        defer { if scope { file.stopAccessingSecurityScopedResource() } }
        let stage = try TransferFile(name: "Records", directory: true)
        defer { stage.discard() }
        let staging = MediaVault(directory: stage.file, session: media.session)
        var coordinationError: NSError?
        var decoded: Result<[JournalEntry], Error>?
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &coordinationError) { source in
            decoded = Result { try DiaryBackup.read(from: source, password: password, staging: staging) }
        }
        if let coordinationError { throw coordinationError }
        guard let decoded else { throw JournalFailure.invalid }
        let entries = try decoded.get()
        var report = RestoreReport()
        var additions = [JournalEntry]()
        for entry in entries {
            try entry.validate()
            guard !entry.isEmpty else { continue }
            let current = try db.entry(entry.day)
            if let current, !current.isEmpty {
                if current.sameContent(as: entry) { report.unchanged += 1 }
                else { report.conflicts.append(entry.day) }
            } else {
                var restored = entry
                restored.reinstating(over: current, at: .now)
                additions.append(restored)
            }
        }
        var created = [URL]()
        var restored = Set<UUID>()
        do {
            try db.transaction {
                let fm = FileManager.default
                for entry in additions {
                    try Task.checkCancellation()
                    for item in entry.media where restored.insert(item.id).inserted {
                        let from = staging.url(for: item)
                        let to = media.url(for: item)
                        if fm.fileExists(atPath: to.path) {
                            guard try staging.digest(from) == media.digest(to) else {
                                throw JournalFailure.invalid
                            }
                        } else {
                            try fm.createDirectory(at: media.directory, withIntermediateDirectories: true)
                            try fm.moveItem(at: from, to: to)
                            created.append(to)
                        }
                    }
                    try db.put(entry)
                    report.added += 1
                }
            }
        } catch {
            for item in created { try? FileManager.default.removeItem(at: item) }
            throw error
        }
        return report
    }

    func export(_ kind: ExportKind, days: Set<Day>) throws -> TransferFile {
        let entries = try snapshot(days)
        guard let first = entries.first, let last = entries.last else { throw JournalFailure.invalid }
        let title = entries.count == 1 ? first.day.description : "\(first.day) 至 \(last.day)"
        let suffix = kind == .pdf ? ".pdf" : kind == .text ? ".txt" : ""
        let result = try TransferFile(name: title + suffix, directory: kind == .originals)
        do {
            switch kind {
            case .pdf:
                try DiaryPDF.write(entries: entries, media: media, to: result.file)
            case .text:
                let text = entries.map(\.presentation).joined(separator: "\n\n\n")
                try Data(text.utf8).write(to: result.file, options: [.withoutOverwriting, .completeFileProtection])
            case .originals:
                for entry in entries {
                    try Task.checkCancellation()
                    var folder = result.file
                    if entries.count > 1 {
                        folder = folder.appending(path: entry.day.description, directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                    }
                    try Data(entry.presentation.utf8).write(to: folder.appending(path: "日记.txt"),
                                                             options: [.withoutOverwriting, .completeFileProtection])
                    for (index, asset) in entry.media.enumerated() {
                        // Untrusted original names can never select a different directory.
                        let suffix = (asset.fileName as NSString).pathExtension
                        let target = folder.appending(path: String(format: "%03d.", index + 1) + suffix)
                        try media.withInput(media.url(for: asset)) { size, read in
                            try MediaVault(directory: folder).write(target, size: size, read: read)
                        }
                    }
                }
            }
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
