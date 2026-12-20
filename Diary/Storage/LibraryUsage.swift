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
            guard let entry = try db.entry(day) else { continue }
            for passage in entry.passages + entry.late {
                for block in passage.blocks {
                    for asset in block.assets { kinds[asset.fileName] = block.kind }
                }
            }
        }
        for file in try media.storedFiles() {
            try Task.checkCancellation()
            try db.checkAccess()
            let bytes = try FileFrames.regularSize(file)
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
