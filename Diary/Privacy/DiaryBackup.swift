import CryptoKit
import DiaryDomain
import Foundation

struct BackupSummary: Equatable, Sendable {
    let days: Int
    let attachments: Int
    // Present only when the authenticated password was a canonical card, never for a merely similar phrase.
    var recoveryFingerprint: Data?
}

/// Format 1: wrapped random file key, entry count, one JSON stream per day,
/// referenced media once in UUID order, authenticated terminator. All lengths
/// after the header are encrypted. The media stage is never the live library.
enum DiaryBackup {
    private static let magic = Data("DIARYAR".utf8) + [1]
    private static let end = Data("finished".utf8)
    private static let invalid = BackupCipher.Failure.invalidData

    static func write(count: Int, media: MediaVault, password: String, to url: URL,
                      progress: Progress? = nil, expected: (String) throws -> AttachmentProof? = { _ in nil },
                      entryAt: (Int) throws -> JournalEntry) throws {
        guard url.isFileURL, count >= 0 else { throw invalid }
        try check(progress, media.session)
        var days = Set<Day>()
        var files = [UUID: OriginalReference]()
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
                try check(progress, media.session)
                let entry = try entryAt(index)
                let data: Data
                do {
                    guard days.insert(entry.day).inserted else { throw invalid }
                    try OriginalReference.collect(entry, in: &files)
                    data = try encoder.encode(entry)
                } catch { throw BackupSourceIssue.entry(entry.day) }
                try frames.write(FileFrames.word(UInt64(data.count)))
                for offset in stride(from: 0, to: data.count, by: FileFrames.chunk) {
                    try frames.write(data[offset..<min(data.count, offset + FileFrames.chunk)])
                }
            }
        }

        // The exact number of unique attachments is known only now.
        progress?.totalUnitCount = Int64(count + files.count) + 1
        progress?.completedUnitCount = Int64(count)
        for file in files.values.sorted(by: { $0.name < $1.name }) {
            do {
                try media.withOriginal(file.name, expected: expected(file.name)) { size, read in
                    try frames.write(FileFrames.word(size))
                    let part = progress?.transferPart(Int64(clamping: size))
                    try FileFrames.chunks(size) { bytes in
                        try check(progress, media.session)
                        try frames.write(read(bytes))
                        part?.completedUnitCount += Int64(bytes)
                    }
                }
            } catch JournalFailure.invalid, JournalFailure.unavailableMedia, CocoaError.fileReadNoSuchFile, is DecodingError {
                throw BackupSourceIssue.original(file.day)
            }
        }
        try frames.write(end)
        try out.synchronize()
        try out.close()
        try check(progress, media.session)
        if fm.fileExists(atPath: url.path) {
            _ = try FileFrames.regularSize(url)
            _ = try fm.replaceItemAt(url, withItemAt: temp, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: temp, to: url)
        }
        progress?.completedUnitCount += 1
    }

    private static func check(_ progress: Progress?, _ session: VaultSession?) throws {
        if Task.isCancelled || progress?.isCancelled == true { throw CancellationError() }
        _ = try session?.read()
    }

    // No database, scratch directory or output vault is required for verification.
    static func verify(from url: URL, password: String, session: VaultSession? = nil,
                       progress: Progress? = nil) throws -> BackupSummary {
        try scan(url, password, session, progress, staging: nil, select: nil) { _ in false }.summary
    }

    // Skipping a day or filtering individual files never skips frame authentication.
    static func read(from url: URL, password: String, staging: MediaVault, progress: Progress? = nil,
                     select: ((String) throws -> Bool)? = nil,
                     onStaged: (AttachmentProof) throws -> Void = { _ in },
                     onVerified: (BackupSummary) -> Void = { _ in },
                     restore: ((JournalEntry) throws -> Void)? = nil,
                     stageEntry: (JournalEntry) throws -> Bool) throws -> [URL] {
        let result = try scan(url, password, staging.session, progress, staging: staging, select: select,
                              onStaged: onStaged, restore: restore, stageEntry)
        onVerified(result.summary)
        return result.created
    }

    private static func scan(_ url: URL, _ password: String, _ session: VaultSession?, _ progress: Progress?,
                             staging: MediaVault?, select: ((String) throws -> Bool)?,
                             onStaged: (AttachmentProof) throws -> Void = { _ in },
                             restore: ((JournalEntry) throws -> Void)? = nil,
                             _ stageEntry: (JournalEntry) throws -> Bool) throws
        -> (summary: BackupSummary, created: [URL]) {
        try check(progress, session)
        let size = try FileFrames.regularSize(url)
        // Restore and repair reserve the final unit for publication.
        progress?.totalUnitCount = Int64(clamping: size + (staging == nil ? 0 : 1))
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard try FileFrames.exactly(magic.count, from: input) == magic else { throw BackupCipher.Failure.unsupported }
        let length = try FileFrames.number(FileFrames.exactly(8, from: input))
        guard length == 84 else { throw invalid }
        let wrapped = try FileFrames.exactly(Int(length), from: input)
        var key: Data
        let parsed = RecoveryCode(parsing: password)
        var fingerprint = parsed?.compact == password ? parsed?.fingerprint : nil
        do { key = try BackupCipher.open(wrapped, password: password) }
        catch BackupCipher.Failure.invalidData {
            // Respect literal old passwords, even ones that look like a grouped recovery key.
            guard let code = parsed, code.compact != password else { throw invalid }
            try check(progress, session)
            key = try BackupCipher.open(wrapped, password: code.compact)
            fingerprint = code.fingerprint
        }
        defer { key.resetBytes(in: key.indices) }
        guard key.count == 32 else { throw invalid }
        let start = try input.offset()
        let header = magic + FileFrames.word(length) + wrapped
        let frames = FileFrames(file: input, key: SymmetricKey(data: key), header: header)
        let count = try FileFrames.number(frames.read(8))
        guard count <= size / 36 else { throw invalid }

        var files = [UUID: OriginalReference]()
        var needed = Set<String>()
        var days = Set<Day>()
        let decoder = JSONDecoder()
        func readEntry(_ stream: FileFrames) throws -> Data {
            let bytes = try FileFrames.number(stream.read(8))
            guard bytes <= size else { throw invalid }
            var data = Data()
            try FileFrames.chunks(bytes) {
                try check(progress, session)
                data.append(try stream.read($0))
            }
            return data
        }
        var accepted = [UInt64: SHA256.Digest]()
        // Count half of each selected text payload when it is published.
        // A text-heavy restore should not sit at 100% while indexing.
        var pending: UInt64 = 0
        for index in 0..<count {
            try autoreleasepool {
                let data = try readEntry(frames)
                let entry = try decoder.decode(JournalEntry.self, from: data)
                guard days.insert(entry.day).inserted else { throw invalid }
                try OriginalReference.collect(entry, in: &files)
                if try stageEntry(entry) {
                    needed.formUnion(entry.media.map(\.fileName))
                    if restore != nil {
                        accepted[index] = SHA256.hash(data: data)
                        pending += UInt64(data.count / 2)
                    }
                }
            }
            progress?.completedUnitCount = Int64(clamping: try input.offset() - pending)
        }

        let fm = FileManager.default
        var created = [URL]()
        var complete = false
        defer {
            if !complete {
                for file in created { try? fm.removeItem(at: file) }
            }
        }
        // Sorting the canonical filenames preserves the original v1 UUID order.
        for name in files.values.map(\.name).sorted() {
            let bytes = try FileFrames.number(frames.read(8))
            guard bytes > 0, bytes <= size else { throw invalid }
            func next(_ count: Int) throws -> Data {
                try check(progress, session)
                let data = try frames.read(count)
                progress?.completedUnitCount = Int64(clamping: try input.offset() - pending)
                return data
            }
            if let staging, needed.contains(name), try select?(name) ?? true {
                let target = staging.directory.appendingPathComponent(name)
                let measurement = AttachmentProof.Measurement()
                try staging.write(target, size: bytes) { try measurement.add(next($0)) }
                created.append(target)
                try onStaged(measurement.proof(name))
            } else {
                try FileFrames.chunks(bytes) { _ = try next($0) }
            }
        }
        guard try frames.read(end.count) == end, try FileFrames.atEnd(input),
              try input.offset() == size else { throw invalid }
        try check(progress, session)
        progress?.completedUnitCount = Int64(clamping: size - pending)
        // Nothing dirties the live database while the file provider or large
        // attachments are still in flight. Reopen just the authenticated entry
        // stream on this coordinated descriptor; retain no second text copy.
        if let restore, let last = accepted.keys.max() {
            try input.seek(toOffset: start)
            let entries = FileFrames(file: input, key: SymmetricKey(data: key), header: header)
            guard try FileFrames.number(entries.read(8)) == count else { throw invalid }
            for index in 0...last {
                try autoreleasepool {
                    let data = try readEntry(entries)
                    guard let digest = accepted[index] else { return }
                    guard SHA256.hash(data: data) == digest else { throw invalid }
                    try restore(decoder.decode(JournalEntry.self, from: data))
                    pending -= UInt64(data.count / 2)
                    progress?.completedUnitCount = Int64(clamping: size - pending)
                }
            }
        }
        complete = true
        return (BackupSummary(days: days.count, attachments: files.count, recoveryFingerprint: fingerprint), created)
    }
}

// Share the reference list across inspection and backup. Keep one date per
// original so the user can find it without a second pass through the library.
struct OriginalReference: Sendable {
    let name: String
    let day: Day
    var expected: AttachmentProof?

    static func collect(_ entry: JournalEntry, in files: inout [UUID: Self]) throws {
        try entry.validate()
        for file in entry.media {
            let name = file.fileName
            if let prior = files[file.id] {
                guard prior.name == name else { throw JournalFailure.invalid }
                if prior.day <= entry.day { continue }
            }
            files[file.id] = Self(name: name, day: entry.day)
        }
    }
}

enum BackupSourceIssue: LocalizedError, Equatable {
    case entry(Day), original(Day)

    var errorDescription: String? {
        switch self {
        case let .entry(day): "\(day) 的日记未通过检查，原有内容已保留。"
        case let .original(day): "\(day) 有原件无法读取。请在「本机储存空间」检查完整性。"
        }
    }
}
