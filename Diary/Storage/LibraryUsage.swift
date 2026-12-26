import Foundation

/// File lengths including encryption overhead. An attachment can occur in
/// several versions of one passage but has only one physical file.
struct LibraryUsage: Hashable, Sendable {
    var journal: UInt64 = 0
    var photos: UInt64 = 0
    var recordings: UInt64 = 0
    var drawings: UInt64 = 0
    var other: UInt64 = 0
    var missing = 0
    var incomplete = false

    var total: UInt64 { journal + photos + recordings + drawings + other }

    static let databaseFiles = ["Journal.sqlite", "Journal.sqlite-journal", "Journal.sqlite-wal", "Journal.sqlite-shm"]

    static func label(_ bytes: UInt64) -> String {
        if bytes == 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    static func journalSize(_ folder: URL) throws -> UInt64 {
        try databaseFiles.reduce(0) { sum, name in
            let url = folder.appending(path: name)
            if !FileManager.default.fileExists(atPath: url.path) { return sum }
            return try sum + FileFrames.regularSize(url)
        }
    }
}

extension JournalStore {
    func storageUsage() throws -> LibraryUsage {
        try db.checkAccess()
        var report = LibraryUsage(journal: try LibraryUsage.journalSize(folder))
        var kinds = [String: DiaryBlock.Kind]()
        for day in try db.daysWithPossibleMedia() {
            try Task.checkCancellation()
            let entry: JournalEntry
            do {
                guard let row = try db.entry(day) else { throw JournalFailure.invalid }
                entry = row
            } catch is DecodingError {
                report.incomplete = true
                continue
            } catch JournalFailure.invalid {
                report.incomplete = true
                continue
            }
            for passage in entry.passages + entry.late {
                for block in passage.blocks {
                    for asset in block.assets { kinds[asset.fileName] = block.kind }
                }
            }
        }
        for file in try media.storedFiles() {
            try Task.checkCancellation()
            try db.checkAccess()
            // A non-file is unreadable, never a gap eligible for automatic replacement.
            let bytes: UInt64
            do { bytes = try FileFrames.regularSize(file) }
            catch {
                report.incomplete = true
                kinds.removeValue(forKey: file.lastPathComponent)
                continue
            }
            switch kinds.removeValue(forKey: file.lastPathComponent) {
            case .photo: report.photos += bytes
            case .audio: report.recordings += bytes
            case .drawing: report.drawings += bytes
            default: report.other += bytes
            }
        }
        report.missing = kinds.count
        return report
    }
}

struct LibraryCheck: Equatable, Sendable {
    var days = 0
    var unreadableDays = 0
    var originals = 0
    var missing = 0
    var unreadable = 0
    var withoutProof = 0
    var firstIssue: Day?

    mutating func noteIssue(on day: Day) { firstIssue = min(day, firstIssue ?? day) }

    var message: String {
        var lines = ["数据库快速检查通过。已核对 \(days) 天、\(originals) 份附件。"]
        if unreadableDays > 0 { lines.append("\(unreadableDays) 天记录无法完整读取，附件统计可能不全。") }
        if missing > 0 { lines.append("缺少 \(missing) 份原件，可从备份补回。") }
        if unreadable > 0 { lines.append("\(unreadable) 份原件无法读完或校验未通过，已保留。") }
        if withoutProof > 0 { lines.append("\(withoutProof) 份旧原件没有历史摘要，只确认了文件可读。") }
        if let firstIssue { lines.append("可先核对 \(firstIssue) 的日记。") }
        return lines.joined(separator: "\n")
    }
}

extension JournalStore {
    func checkLibrary(progress: Progress? = nil) async throws -> LibraryCheck {
        guard canMaintainLibrary, !synchronizing else { throw JournalFailure.busy }
        let source = db, version = db.contentVersion, transfer = transferRevision
        guard let access = media.session.openID else { throw CancellationError() }
        func checkSnapshot() throws {
            if Task.isCancelled || progress?.isCancelled == true || access != media.session.openID {
                throw CancellationError()
            }
            try db.checkAccess()
            guard db === source, db.contentVersion == version, transfer == transferRevision,
                  canMaintainLibrary, !synchronizing else { throw JournalFailure.busy }
        }
        try checkSnapshot()
        try db.quickCheck()
        // The summary/search indexes can lag a draft. Read authoritative rows, including tombstones.
        let days = try db.days(visibleOnly: false)
        var report = LibraryCheck()
        var originals = [UUID: OriginalReference]()
        for (i, day) in days.enumerated() {
            if i % 32 == 0 { await Task.yield() }
            try checkSnapshot()
            do {
                try autoreleasepool {
                    guard let entry = try db.entry(day) else { throw JournalFailure.invalid }
                    try OriginalReference.collect(entry, in: &originals)
                    if !entry.isEmpty { report.days += 1 }
                }
            } catch is DecodingError, JournalFailure.invalid {
                report.unreadableDays += 1
                report.noteIssue(on: day)
            }
        }
        report.originals = originals.count
        for (index, id) in originals.keys.enumerated() {
            if index.isMultiple(of: 64) { await Task.yield(); try checkSnapshot() }
            guard let original = originals[id] else { continue }
            do {
                originals[id]?.expected = try db.originalProof(original.name)
            } catch JournalFailure.invalid {
                report.unreadable += 1
                report.noteIssue(on: original.day)
                originals[id] = nil
            }
        }
        progress?.totalUnitCount = Int64(originals.count + 1)
        let reader = try media.borrowing(access)
        let result = try await reader.checkOriginals(originals, report: report, progress: progress)
        try checkSnapshot()
        progress?.completedUnitCount += 1
        return result
    }
}

extension MediaVault {
    // Only ENOENT means absent. Permission failures, links and malformed originals stay untouched.
    func isMissing(_ name: String) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)
            return false
        } catch CocoaError.fileReadNoSuchFile { return true }
        catch CocoaError.fileNoSuchFile { return true }
    }

    func checkDirectory() throws {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw JournalFailure.invalid }
        } catch CocoaError.fileReadNoSuchFile { return }
    }

    // Release the database actor during long reads. One original at a time, no decoding or cache fill.
    @concurrent fileprivate func checkOriginals(_ originals: [UUID: OriginalReference], report: LibraryCheck,
                                               progress: Progress?) async throws -> LibraryCheck {
        try checkDirectory()
        var result = report
        let key = try session.read()
        for file in originals.values {
            let name = file.name
            try Task.checkCancellation()
            if progress?.isCancelled == true { throw CancellationError() }
            guard try session.read() == key else { throw JournalFailure.busy }
            let part = progress?.transferPart(1)
            defer { if let part { part.completedUnitCount = part.totalUnitCount } }
            do {
                if try isMissing(name) {
                    result.missing += 1
                    result.noteIssue(on: file.day)
                    continue
                }
                _ = try proof(name, expected: file.expected, progress: part)
                if file.expected == nil && key == nil { result.withoutProof += 1 }
            } catch is CancellationError { throw CancellationError() }
            catch {
                guard try session.read() == key else { throw JournalFailure.busy }
                result.unreadable += 1
                result.noteIssue(on: file.day)
            }
        }
        return result
    }
}
