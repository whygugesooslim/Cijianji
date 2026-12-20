import CryptoKit
import Foundation
import ImageIO
import Synchronization

private final class WriteTracker: Sendable {
    let count = Mutex(0)
}

struct MediaVault: Sendable {
    let directory: URL
    let session: VaultSession
    private let writes = WriteTracker()

    init(directory: URL, session: VaultSession = VaultSession()) {
        self.directory = directory
        self.session = session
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

    private final class ImageProviderContext {
        let reader: MediaSliceReader
        let error = Mutex<Error?>(nil)
        var failure: Error? { error.withLock { $0 } }
        init(reader: MediaSliceReader) { self.reader = reader }
    }

    func withImageSource<T>(_ file: MediaFile, _ body: (CGImageSource) throws -> T) throws -> T {
        let initialKey = try session.read()
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        if initialKey == nil {
            guard let _ = try? FileFrames.regularSize(url(for: file)) else { throw JournalFailure.unavailableMedia }
            guard let source = CGImageSourceCreateWithURL(url(for: file) as CFURL, options) else {
                throw JournalFailure.invalid
            }
            let result = try body(source)
            try Task.checkCancellation()
            guard try session.read() == nil else { throw JournalFailure.busy }
            return result
        }
        let slice = try reader(for: file, maxCachedChunks: 1)
        defer { slice.close() }
        guard slice.mediaSize > 0, slice.mediaSize <= UInt64(off_t.max) else { throw JournalFailure.invalid }
        let context = ImageProviderContext(reader: slice)
        let retained = Unmanaged.passRetained(context).toOpaque()
        var callbacks = CGDataProviderDirectCallbacks(
            version: 0,
            getBytePointer: nil,
            releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, position, count in
                guard let info, count > 0, position >= 0 else { return 0 }
                let ctx = Unmanaged<ImageProviderContext>.fromOpaque(info).takeUnretainedValue()
                if ctx.failure != nil { return 0 }
                do {
                    var copied = 0
                    while copied < count {
                        let offset = UInt64(position) + UInt64(copied)
                        guard offset < ctx.reader.mediaSize else { break }
                        let length = min(count - copied, FileFrames.chunk - Int(offset % UInt64(FileFrames.chunk)))
                        let bytes = try ctx.reader.read(offset: offset, count: length)
                        guard !bytes.isEmpty else { break }
                        bytes.copyBytes(to: buffer.advanced(by: copied).assumingMemoryBound(to: UInt8.self), count: bytes.count)
                        copied += bytes.count
                    }
                    return copied
                } catch {
                    ctx.error.withLock { $0 = error }
                    return 0
                }
            },
            releaseInfo: { info in
                guard let info else { return }
                Unmanaged<ImageProviderContext>.fromOpaque(info).release()
            }
        )
        guard let provider = CGDataProvider(directInfo: retained, size: off_t(slice.mediaSize), callbacks: &callbacks) else {
            Unmanaged<ImageProviderContext>.fromOpaque(retained).release()
            throw JournalFailure.invalid
        }
        guard let source = CGImageSourceCreateWithDataProvider(provider, options) else {
            if let failure = context.failure { throw failure }
            throw JournalFailure.invalid
        }
        let result: T
        do {
            result = try body(source)
        } catch {
            if let failure = context.failure { throw failure }
            throw error
        }
        if let failure = context.failure { throw failure }
        try Task.checkCancellation()
        guard try session.read() == initialKey else { throw JournalFailure.busy }
        return result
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
    func write(_ target: URL, size: UInt64, replacing: Bool = false,
               progress: Progress? = nil, validate: () throws -> Void = {}, read: (Int) throws -> Data) throws {
        let key = try session.read()
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw JournalFailure.invalid }
        let temp = directory.appending(path: ".\(UUID().uuidString).partial")
        try Data().write(to: temp, options: [.withoutOverwriting, .completeFileProtection])
        defer { try? fm.removeItem(at: temp) }
        let output = try FileHandle(forWritingTo: temp)
        defer { try? output.close() }
        let frames = try FileFrames.media(output, name: target.lastPathComponent, key: key, writing: true)
        if key != nil { try frames.write(FileFrames.word(size)) }
        try FileFrames.chunks(size) { count in
            let data = try read(count)
            guard data.count == count else { throw JournalFailure.invalid }
            try frames.write(data)
            progress?.completedUnitCount += Int64(count)
        }
        try output.close()
        try validate()
        try Task.checkCancellation()
        guard try session.read() == key else { throw JournalFailure.busy }
        if replacing, fm.fileExists(atPath: target.path) {
            _ = try FileFrames.regularSize(target)
            _ = try fm.replaceItemAt(target, withItemAt: temp, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: temp, to: target)
        }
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
        if try session.read() != nil {
            try MediaVault(directory: Self.scratch).withInput(input) { size, read in
                try write(url(for: file), size: size, read: read)
            }
            discardTemporary(input)
        } else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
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
