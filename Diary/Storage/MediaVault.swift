import CryptoKit
import Darwin
import DiaryDomain
import Foundation
import Synchronization

// Lock the directory itself, never SQLite's file or a removable marker.
// Separate open descriptors compete even within a single process.
final class DirectoryLease: Sendable {
    private let file: FileHandle

    init(_ folder: URL, exclusive: Bool = false) throws {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        let fd = Darwin.open(folder.path, flags | (exclusive ? O_EXLOCK : O_SHLOCK))
        guard fd >= 0 else {
            if errno == EWOULDBLOCK { throw JournalFailure.busy }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var held = stat(), current = stat()
        guard fstat(fd, &held) == 0, lstat(folder.path, &current) == 0,
              held.st_dev == current.st_dev, held.st_ino == current.st_ino else { throw JournalFailure.busy }
    }

    func reserve() throws {
        guard flock(file.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else { throw JournalFailure.busy }
    }

    func share() throws {
        guard flock(file.fileDescriptor, LOCK_SH | LOCK_NB) == 0 else { throw JournalFailure.busy }
    }

    func release() { try? file.close() }
}

// Always measure the original bytes, regardless of the on-disk protection.
// This is the same evidence that accompanies a folder snapshot.
struct AttachmentProof: Codable, Equatable, Sendable {
    let fileName: String
    let size: UInt64
    let digest: Data

    func valid(for name: String? = nil) -> Bool {
        (name == nil || fileName == name) && size > 0 && digest.count == SHA256.Digest.byteCount
    }

    // One instance per sequential stream. Neither the source nor the
    // destination needs a second pass to learn the resulting digest.
    final class Measurement {
        let expectedSize: UInt64?
        private var hash = SHA256()
        private var size: UInt64 = 0

        init(expectedSize: UInt64? = nil) { self.expectedSize = expectedSize }

        func add(_ bytes: Data) -> Data {
            hash.update(data: bytes)
            size += UInt64(bytes.count)
            return bytes
        }

        func proof(_ name: String) -> AttachmentProof {
            AttachmentProof(fileName: name, size: size, digest: Data(hash.finalize()))
        }
    }
}

private final class WriteTracker: Sendable {
    struct Pending {
        var proofs = [String: AttachmentProof]()
        var lease: DirectoryLease?
        var library: (@Sendable () throws -> DirectoryLease)?
    }
    let count = Mutex(0)
    let pending = Mutex(Pending())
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

    // A photo import may outlive its store. The original directory must
    // still be current when the import starts, and stay so until publication.
    func bind(to lease: DirectoryLease) {
        let parent = directory.deletingLastPathComponent()
        writes.pending.withLock { pending in
            pending.library = { [weak lease] in
                let held = try DirectoryLease(parent)
                guard lease != nil else { throw JournalFailure.busy }
                return held
            }
        }
    }

    func beginWriteActivity() {
        writes.count.withLock { $0 += 1 }
    }

    func endWriteActivity() {
        writes.count.withLock { $0 = max(0, $0 - 1) }
    }

    func url(for file: MediaFile) -> URL {
        directory.appendingPathComponent(file.fileName)
    }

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

    func save(_ data: Data, as file: MediaFile) throws {
        var offset = data.startIndex
        try writeOriginal(file, size: UInt64(data.count), replacing: true) { count in
            defer { offset += count }
            return data[offset..<(offset + count)]
        }
    }

    func holdOriginals() throws -> DirectoryLease {
        _ = try session.read()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.complete])
        return try DirectoryLease(directory)
    }

    func writeOriginal(_ file: MediaFile, size: UInt64, replacing: Bool = false,
                       validate: () throws -> Void = {}, read: (Int) throws -> Data) throws {
        beginWriteActivity()
        defer { endWriteActivity() }
        let library = try writes.pending.withLock { $0.library }?()
        defer { withExtendedLifetime(library) {} }
        let lease = try holdOriginals()
        let measurement = AttachmentProof.Measurement()
        try write(url(for: file), size: size, replacing: replacing, validate: validate) { count in
            try Task.checkCancellation()
            return try measurement.add(read(count))
        }
        rememberWrite(measurement.proof(file.fileName), lease: lease)
    }

    // Publication may precede the first autosave. Only the journal transaction
    // that accepts this reference can retire its pending measurement.
    func rememberWrite(_ proof: AttachmentProof, lease: DirectoryLease? = nil) {
        writes.pending.withLock {
            $0.proofs[proof.fileName] = proof
            if let lease { $0.lease = lease }
        }
    }

    func pendingProofs(for entry: JournalEntry) -> [AttachmentProof] {
        writes.pending.withLock { pending in
            pending.proofs.isEmpty ? [] : entry.media.compactMap { pending.proofs[$0.fileName] }
        }
    }

    func committed(_ originals: [AttachmentProof]) {
        guard !originals.isEmpty else { return }
        writes.pending.withLock { pending in
            for proof in originals where pending.proofs[proof.fileName] == proof { pending.proofs[proof.fileName] = nil }
            if pending.proofs.isEmpty { pending.lease = nil }
        }
    }

    func endEditing() {
        writes.pending.withLock { $0.lease = nil }
    }

    func removeOriginal(at url: URL) throws {
        guard url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path
        else { throw JournalFailure.invalid }
        try FileManager.default.removeItem(at: url)
        writes.pending.withLock {
            $0.proofs[url.lastPathComponent] = nil
            if $0.proofs.isEmpty { $0.lease = nil }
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

    func withInput(_ source: URL, measuring: AttachmentProof.Measurement? = nil,
                   _ body: (UInt64, (Int) throws -> Data) throws -> Void) throws {
        let key = try session.read()
        guard let bytes = try? FileFrames.regularSize(source) else { throw JournalFailure.unavailableMedia }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        do {
            let frames = try FileFrames.media(input, name: source.lastPathComponent, key: key, writing: false)
            let size = try frames.mediaSize(stored: bytes)
            if let measuring {
                guard size > 0, measuring.expectedSize == nil || measuring.expectedSize == size
                else { throw JournalFailure.invalid }
            }
            try body(size) { count in
                guard try session.read() == key else { throw JournalFailure.busy }
                try Task.checkCancellation()
                let chunk = try frames.read(count)
                return measuring?.add(chunk) ?? chunk
            }
            guard try FileFrames.atEnd(input) else { throw JournalFailure.invalid }
        } catch is BackupCipher.Failure {
            // A damaged local attachment is unrelated to the user's backup password.
            throw JournalFailure.invalid
        }
    }

    @discardableResult
    func withOriginal(_ name: String, expected: AttachmentProof? = nil,
                      _ body: (UInt64, (Int) throws -> Data) throws -> Void) throws -> AttachmentProof {
        let measurement = AttachmentProof.Measurement(expectedSize: expected?.size)
        try withInput(directory.appendingPathComponent(name), measuring: measurement, body)
        let result = measurement.proof(name)
        guard result.size > 0, expected == nil || result == expected else { throw JournalFailure.invalid }
        return result
    }

    func proof(_ name: String, expected: AttachmentProof? = nil, progress: Progress? = nil,
               checking: () throws -> Void = {}) throws -> AttachmentProof {
        try withOriginal(name, expected: expected) { size, read in
            progress?.totalUnitCount = Int64(clamping: size)
            try FileFrames.chunks(size) { count in
                try checking()
                if progress?.isCancelled == true { throw CancellationError() }
                _ = try read(count)
                progress?.completedUnitCount += Int64(count)
            }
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
}
