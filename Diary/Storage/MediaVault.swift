import CryptoKit
import Foundation
import Synchronization

private final class WriteTracker: Sendable {
    let count = Mutex(0)
}

struct MediaVault: Sendable {
    let directory: URL
    let session: VaultSession
    private let writes: WriteTracker

    init(directory: URL, session: VaultSession = VaultSession()) {
        self.directory = directory
        self.session = session
        writes = WriteTracker()
    }

    private init(borrowing vault: MediaVault, session: VaultSession) {
        directory = vault.directory
        self.session = session
        writes = vault.writes
    }

    // A transfer must stop even if the same key is unlocked again immediately.
    func borrowing(_ access: UUID) throws -> MediaVault {
        let permit = VaultSession(try session.read(), authorizedBy: session)
        guard session.openID == access else { throw CancellationError() }
        return MediaVault(borrowing: self, session: permit)
    }

    var hasActiveWrites: Bool { writes.count.withLock { $0 > 0 } }

    func beginWriteActivity() {
        writes.count.withLock { $0 += 1 }
    }

    func endWriteActivity() {
        writes.count.withLock { $0 = max(0, $0 - 1) }
    }

    func url(for file: MediaFile) -> URL {
        directory.appendingPathComponent(file.fileName)
    }

    func save(_ data: Data, as file: MediaFile) throws {
        beginWriteActivity()
        defer { endWriteActivity() }
        var offset = data.startIndex
        try write(url(for: file), size: UInt64(data.count), replacing: true) { count in
            defer { offset += count }
            return data[offset..<(offset + count)]
        }
    }

    func load(_ file: MediaFile) throws -> Data {
        if try session.read() == nil { return try Data(contentsOf: url(for: file), options: .mappedIfSafe) }
        var data = Data()
        try withInput(url(for: file)) { size, read in
            data.reserveCapacity(Int(size))
            try FileFrames.chunks(size) { data.append(try read($0)) }
        }
        return data
    }

    func reader(for file: MediaFile, maxCachedChunks: Int = 1) throws -> MediaSliceReader {
        try MediaSliceReader(url: url(for: file), session: session, maxCachedChunks: maxCachedChunks)
    }

    func withInput(_ source: URL, _ body: (UInt64, (Int) throws -> Data) throws -> Void) throws {
        let key = try session.read()
        guard let bytes = try? FileFrames.regularSize(source) else { throw JournalFailure.unavailableMedia }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        do {
            let frames = try FileFrames.media(input, name: source.lastPathComponent, key: key, writing: false)
            let size = try frames.mediaSize(stored: bytes)
            try body(size) { count in
                guard try session.read() == key else { throw JournalFailure.busy }
                return try frames.read(count)
            }
            guard try FileFrames.atEnd(input) else { throw JournalFailure.invalid }
        } catch is BackupCipher.Failure {
            // A damaged local attachment is unrelated to the user's backup password.
            throw JournalFailure.invalid
        }
    }

    /// Publish only a completely written file. Bind to the final name even in a restore stage.
    func write(_ target: URL, size: UInt64, replacing: Bool = false, durable: Bool = true,
               progress: Progress? = nil, validate: () throws -> Void = {}, read: (Int) throws -> Data) throws {
        let key = try session.read()
        try FileFrames.MediaWriter(target: target, key: key).write(
            size: size, replacing: replacing, durable: durable, progress: progress, validate: {
                try validate()
                guard try session.read() == key else { throw JournalFailure.busy }
            }, read: read)
    }

    func digest(_ source: URL, progress: Progress? = nil) throws -> SHA256.Digest {
        var hash = SHA256()
        try withInput(source) { size, read in
            try FileFrames.chunks(size) { count in
                if progress?.isCancelled == true { throw CancellationError() }
                hash.update(data: try read(count))
                progress?.completedUnitCount += Int64(count)
            }
        }
        return hash.finalize()
    }

    static func isPartial(_ file: URL) -> Bool {
        guard file.pathExtension == "partial" else { return false }
        let stem = file.deletingPathExtension().lastPathComponent
        guard stem.first == ".", let id = UUID(uuidString: String(stem.dropFirst())) else { return false }
        return stem == "." + id.uuidString
    }

    func storedFiles(includingPartial: Bool = false) throws -> [URL] {
        let fm = FileManager.default
        do {
            guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw JournalFailure.invalid }
        } catch CocoaError.fileReadNoSuchFile { return [] }
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        // A terminated write was never published or bound to this temporary name.
        return includingPartial ? files : files.filter { !Self.isPartial($0) }
    }

    /// Offline migration includes attachments not yet referenced by the index.
    func copyContents(to target: MediaVault, files: [URL]? = nil, progress: Progress? = nil) throws {
        for source in try files ?? storedFiles() {
            try Task.checkCancellation()
            let destination = target.directory.appending(path: source.lastPathComponent)
            var hash = SHA256()
            try withInput(source) { size, read in
                try target.write(destination, size: size, progress: progress) { count in
                    if progress?.isCancelled == true { throw CancellationError() }
                    let bytes = try read(count)
                    hash.update(data: bytes)
                    return bytes
                }
            }
            guard try target.digest(destination, progress: progress) == hash.finalize() else { throw JournalFailure.invalid }
        }
    }

    static let scratch = URL.temporaryDirectory.appending(path: "DiaryAudio", directoryHint: .isDirectory)

    func temporaryURL(extension ext: String) throws -> URL {
        _ = try session.read()
        try FileManager.default.createDirectory(at: Self.scratch, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        return Self.scratch.appendingPathComponent(MediaFile(name: "audio." + ext).fileName)
    }

    func commitTemporary(_ input: URL, as file: MediaFile) throws {
        beginWriteActivity()
        defer { endWriteActivity() }
        let fm = FileManager.default
        guard input.deletingLastPathComponent().standardizedFileURL.path == Self.scratch.standardizedFileURL.path,
              UUID(uuidString: input.deletingPathExtension().lastPathComponent) != nil,
              try input.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              try input.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw JournalFailure.invalid
        }
        if let key = try session.read() {
            try MediaVault(directory: Self.scratch).withInput(input) { size, read in
                try write(url(for: file), size: size) { count in
                    try Task.checkCancellation()
                    guard try session.read() == key else { throw JournalFailure.busy }
                    return try read(count)
                }
            }
            discardTemporary(input)
        } else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.protectionKey: FileProtectionType.complete])
            try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: input.path)
            try fm.moveItem(at: input, to: url(for: file))
        }
    }

    func discardTemporary(_ url: URL) {
        if url.deletingLastPathComponent().standardizedFileURL.path == Self.scratch.standardizedFileURL.path,
           UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
           FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
