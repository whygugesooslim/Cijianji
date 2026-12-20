import CryptoKit
import Foundation

/// Format 1: wrapped random file key, entry count, one JSON stream per day,
/// referenced media once in UUID order, authenticated terminator. All lengths
/// after the header are encrypted. The media stage is never the live library.
enum DiaryBackup {
    private static let magic = Data("DIARYAR".utf8) + [1]
    private static let end = Data("finished".utf8)
    private static let invalid = BackupCipher.Failure.invalidData

    static func write(count: Int, media: MediaVault, password: String, to url: URL,
                      progress: Progress? = nil, entryAt: (Int) throws -> JournalEntry) throws {
        guard url.isFileURL, count >= 0 else { throw invalid }
        var days = Set<Day>()
        var files = [UUID: String]()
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
        try frames.write(FileFrames.word(UInt64(count)))
        let encoder = JSONEncoder()
        for index in 0..<count {
            try autoreleasepool {
                let entry = try entryAt(index)
                guard days.insert(entry.day).inserted else { throw invalid }
                try collect(entry, in: &files)
                let data = try encoder.encode(entry)
                try frames.write(FileFrames.word(UInt64(data.count)))
                for offset in stride(from: 0, to: data.count, by: FileFrames.chunk) {
                    try frames.write(data[offset..<min(data.count, offset + FileFrames.chunk)])
                }
            }
        }

        // The exact number of unique attachments is known only now.
        progress?.totalUnitCount = Int64(count + files.count) + 1
        progress?.completedUnitCount = Int64(count)
        for name in files.values.sorted() {
            try media.withInput(media.directory.appendingPathComponent(name)) { size, read in
                guard size > 0 else { throw JournalFailure.unavailableMedia }
                try frames.write(FileFrames.word(size))
                let part = progress?.transferPart(Int64(clamping: size))
                try FileFrames.chunks(size) { bytes in
                    try frames.write(read(bytes))
                    part?.completedUnitCount += Int64(bytes)
                }
            }
        }
        try frames.write(end)
        try out.synchronize()
        try out.close()
        try Task.checkCancellation()
        _ = try media.session.read()
        if fm.fileExists(atPath: url.path) {
            _ = try FileFrames.regularSize(url)
            _ = try fm.replaceItemAt(url, withItemAt: temp, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: temp, to: url)
        }
        progress?.completedUnitCount += 1
    }

    // The caller stages each day in a single transaction. A false return skips
    // the media copy for that day, never authentication of the corresponding bytes.
    static func read(from url: URL, password: String, staging: MediaVault, progress: Progress? = nil,
                     stageEntry: (JournalEntry) throws -> Bool) throws -> [URL] {
        let size = try FileFrames.regularSize(url)
        // Reserve completion for the live database transaction.
        progress?.totalUnitCount = Int64(clamping: size + 1)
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

        var files = [UUID: String]()
        var needed = Set<String>()
        var days = Set<Day>()
        let decoder = JSONDecoder()
        for _ in 0..<count {
            let bytes = try FileFrames.number(frames.read(8))
            guard bytes <= size else { throw invalid }
            try autoreleasepool {
                var data = Data()
                try FileFrames.chunks(bytes) { data.append(try frames.read($0)) }
                let entry = try decoder.decode(JournalEntry.self, from: data)
                guard days.insert(entry.day).inserted else { throw invalid }
                try collect(entry, in: &files)
                if try stageEntry(entry) { needed.formUnion(entry.media.map(\.fileName)) }
            }
            progress?.completedUnitCount = Int64(clamping: try input.offset())
        }

        let fm = FileManager.default
        var created = [URL]()
        var complete = false
        defer {
            if !complete {
                for file in created { try? fm.removeItem(at: file) }
            }
        }
        for name in files.values.sorted() {
            let bytes = try FileFrames.number(frames.read(8))
            guard bytes > 0, bytes <= size else { throw invalid }
            func next(_ count: Int) throws -> Data {
                _ = try staging.session.read()
                let data = try frames.read(count)
                progress?.completedUnitCount = Int64(clamping: try input.offset())
                return data
            }
            if needed.contains(name) {
                let target = staging.directory.appendingPathComponent(name)
                try staging.write(target, size: bytes, read: next)
                created.append(target)
            } else {
                try FileFrames.chunks(bytes) { _ = try next($0) }
            }
        }
        guard try frames.read(end.count) == end, try FileFrames.atEnd(input) else { throw invalid }
        progress?.completedUnitCount = Int64(clamping: size)
        complete = true
        return created
    }

    // fileName is always a canonical UUID plus a sanitized extension.
    // Sorting these names preserves the version 1 UUID order.
    private static func collect(_ entry: JournalEntry, in files: inout [UUID: String]) throws {
        for file in entry.media {
            let name = file.fileName
            if let prior = files[file.id], prior != name { throw invalid }
            files[file.id] = name
        }
    }
}
