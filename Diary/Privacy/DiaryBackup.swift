import CryptoKit
import Foundation

/// Format 1: wrapped random file key, entry count, one JSON stream per day,
/// referenced media once in UUID order, authenticated terminator. All lengths
/// after the header are encrypted. The media stage is never the live library.
enum DiaryBackup {
    private static let magic = Data("DIARYAR".utf8) + [1]
    private static let end = Data("finished".utf8)
    private static let chunk = 1 << 20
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
        let header = magic + word(UInt64(wrapped.count)) + wrapped
        try out.write(contentsOf: header)
        let frames = Frames(file: out, key: key, header: header)
        try frames.write(word(UInt64(entries.count)))
        let encoder = JSONEncoder()
        for entry in entries {
            try autoreleasepool {
                let data = try encoder.encode(entry)
                try frames.write(word(UInt64(data.count)))
                for offset in stride(from: 0, to: data.count, by: chunk) {
                    try frames.write(data[offset..<min(data.count, offset + chunk)])
                }
            }
        }

        for file in files {
            let source = media.url(for: file)
            guard let size = try? regularSize(source), size > 0 else { throw JournalFailure.unavailableMedia }
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            try frames.write(word(size))
            try chunks(size) { count in try frames.write(exactly(count, from: input)) }
            guard try atEnd(input) else { throw invalid }
        }
        try frames.write(end)
        try out.synchronize()
        try out.close()
        if fm.fileExists(atPath: url.path) {
            _ = try regularSize(url)
            _ = try fm.replaceItemAt(url, withItemAt: temp, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: temp, to: url)
        }
    }

    static func read(from url: URL, password: String, staging: MediaVault) throws -> [JournalEntry] {
        let size = try regularSize(url)
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard try exactly(magic.count, from: input) == magic else { throw BackupCipher.Failure.unsupported }
        let length = try number(exactly(8, from: input))
        guard (1...512).contains(length) else { throw invalid }
        let wrapped = try exactly(Int(length), from: input)
        let key = try BackupCipher.open(wrapped, password: password)
        guard key.count == 32 else { throw invalid }
        let frames = Frames(file: input, key: SymmetricKey(data: key), header: magic + word(length) + wrapped)
        let count = try number(frames.read(8))
        guard count <= size / 36 else { throw invalid }

        var entries = [JournalEntry]()
        var days = Set<Day>()
        let decoder = JSONDecoder()
        for _ in 0..<count {
            let bytes = try number(frames.read(8))
            guard bytes <= size else { throw invalid }
            let entry: JournalEntry = try autoreleasepool {
                var data = Data()
                try chunks(bytes) { data.append(try frames.read($0)) }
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
        let files = try attachments(entries)
        if !files.isEmpty {
            try fm.createDirectory(at: staging.directory, withIntermediateDirectories: true)
            guard try fm.attributesOfItem(atPath: staging.directory.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw invalid }
        }
        for file in files {
            let bytes = try number(frames.read(8))
            guard bytes > 0, bytes <= size else { throw invalid }
            let target = staging.url(for: file)
            try Data().write(to: target, options: [.withoutOverwriting, .completeFileProtection])
            created.append(target)
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            try chunks(bytes) { count in try output.write(contentsOf: frames.read(count)) }
            try output.close()
        }
        guard try frames.read(end.count) == end, try atEnd(input) else { throw invalid }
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

    private static func regularSize(_ url: URL) throws -> UInt64 {
        guard url.isFileURL else { throw invalid }
        let info = try FileManager.default.attributesOfItem(atPath: url.path)
        guard info[.type] as? FileAttributeType == .typeRegular, let length = info[.size] as? NSNumber
        else { throw invalid }
        return length.uint64Value
    }

    private static func chunks(_ length: UInt64, _ body: (Int) throws -> Void) throws {
        var remaining = length
        while remaining > 0 {
            let n = min(remaining, UInt64(chunk))
            try autoreleasepool { try body(Int(n)) }
            remaining -= n
        }
    }

    private static func exactly(_ count: Int, from handle: FileHandle) throws -> Data {
        var result = Data()
        while result.count < count {
            guard let next = try handle.read(upToCount: count - result.count), !next.isEmpty else { throw invalid }
            result.append(next)
        }
        return result
    }

    private static func atEnd(_ input: FileHandle) throws -> Bool {
        try input.read(upToCount: 1)?.isEmpty ?? true
    }

    private static func word(_ value: UInt64) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    private static func number(_ data: Data) -> UInt64 {
        data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }
    }

    private final class Frames {
        let file: FileHandle
        let key: SymmetricKey
        let binding: Data
        var sequence: UInt64 = 0

        init(file: FileHandle, key: SymmetricKey, header: Data) {
            self.file = file
            self.key = key
            binding = Data(SHA256.hash(data: header))
        }

        func write(_ plain: Data) throws {
            try Task.checkCancellation()
            let box = try AES.GCM.seal(plain, using: key, authenticating: binding + word(sequence))
            guard let bytes = box.combined else { throw invalid }
            try file.write(contentsOf: bytes)
            sequence += 1
        }

        func read(_ count: Int) throws -> Data {
            try Task.checkCancellation()
            let bytes = try exactly(count + 28, from: file)
            do {
                let box = try AES.GCM.SealedBox(combined: bytes)
                let plain = try AES.GCM.open(box, using: key, authenticating: binding + word(sequence))
                sequence += 1
                return plain
            } catch {
                throw invalid
            }
        }
    }
}
