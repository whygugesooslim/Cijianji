import CryptoKit
import Foundation

/// Format 1: wrapped random file key, entry count, one JSON stream per day,
/// referenced media once in UUID order, authenticated terminator. All lengths
/// after the header are encrypted. The media stage is never the live library.
enum DiaryBackup {
    private static let magic = Data("DIARYAR".utf8) + [1]
    private static let end = Data("finished".utf8)
    private static let invalid = BackupCipher.Failure.invalidData

    static func write(entries: [JournalEntry], media: MediaVault, password: String, to url: URL) throws {
        guard url.isFileURL, Set(entries.map(\.day)).count == entries.count else { throw invalid }
        let files = try attachments(entries)
        let fm = FileManager.default
        let temp = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).partial")
        try Data().write(to: temp, options: [.withoutOverwriting, .completeFileProtection])
        defer { try? fm.removeItem(at: temp) }
        let out = try FileHandle(forWritingTo: temp)
        defer { try? out.close() }
        let key = SymmetricKey(size: .bits256)
        let wrapped = try key.withUnsafeBytes { try BackupCipher.seal(Data($0), password: password) }
        let header = magic + FileFrames.word(UInt64(wrapped.count)) + wrapped
        try out.write(contentsOf: header)
        let frames = FileFrames(file: out, key: key, header: header)
        try frames.write(FileFrames.word(UInt64(entries.count)))
        let encoder = JSONEncoder()
        for entry in entries {
            try autoreleasepool {
                let data = try encoder.encode(entry)
                try frames.write(FileFrames.word(UInt64(data.count)))
                for offset in stride(from: 0, to: data.count, by: FileFrames.chunk) {
                    try frames.write(data[offset..<min(data.count, offset + FileFrames.chunk)])
                }
            }
        }

        for file in files {
            try media.withInput(media.url(for: file)) { size, read in
                guard size > 0 else { throw JournalFailure.unavailableMedia }
                try frames.write(FileFrames.word(size))
                try FileFrames.chunks(size) { count in try frames.write(read(count)) }
            }
        }
        try frames.write(end)
        try out.synchronize()
        try out.close()
        if fm.fileExists(atPath: url.path) {
            _ = try FileFrames.regularSize(url)
            _ = try fm.replaceItemAt(url, withItemAt: temp, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: temp, to: url)
        }
    }

    static func read(from url: URL, password: String, staging: MediaVault) throws -> [JournalEntry] {
        let size = try FileFrames.regularSize(url)
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard try FileFrames.exactly(magic.count, from: input) == magic else { throw BackupCipher.Failure.unsupported }
        let length = try FileFrames.number(FileFrames.exactly(8, from: input))
        guard (1...512).contains(length) else { throw invalid }
        let wrapped = try FileFrames.exactly(Int(length), from: input)
        let key = try BackupCipher.open(wrapped, password: password)
        guard key.count == 32 else { throw invalid }
        let frames = FileFrames(file: input, key: SymmetricKey(data: key), header: magic + FileFrames.word(length) + wrapped)
        let count = try FileFrames.number(frames.read(8))
        guard count <= size / 36 else { throw invalid }

        var entries = [JournalEntry]()
        var days = Set<Day>()
        let decoder = JSONDecoder()
        for _ in 0..<count {
            let bytes = try FileFrames.number(frames.read(8))
            guard bytes <= size else { throw invalid }
            let entry: JournalEntry = try autoreleasepool {
                var data = Data()
                try FileFrames.chunks(bytes) { data.append(try frames.read($0)) }
                return try decoder.decode(JournalEntry.self, from: data)
            }
            guard days.insert(entry.day).inserted else { throw invalid }
            entries.append(entry)
        }

        let fm = FileManager.default
        var created = [URL]()
        var complete = false
        defer {
            if !complete {
                for file in created { try? fm.removeItem(at: file) }
            }
        }
        for file in try attachments(entries) {
            let bytes = try FileFrames.number(frames.read(8))
            guard bytes > 0, bytes <= size else { throw invalid }
            let target = staging.url(for: file)
            try staging.write(target, size: bytes, read: frames.read)
            created.append(target)
        }
        guard try frames.read(end.count) == end, try FileFrames.atEnd(input) else { throw invalid }
        complete = true
        return entries
    }

    private static func attachments(_ entries: [JournalEntry]) throws -> [MediaFile] {
        var unique = [UUID: MediaFile]()
        for entry in entries {
            for file in entry.media {
                if let prior = unique[file.id], prior.fileName != file.fileName { throw invalid }
                unique[file.id] = file
            }
        }
        return unique.values.sorted { $0.id.uuidString < $1.id.uuidString }
    }
}
