import CryptoKit
import Foundation

struct MediaVault: Sendable {
    let directory: URL
    let session: VaultSession

    init(directory: URL, session: VaultSession = VaultSession()) {
        self.directory = directory
        self.session = session
    }

    func url(for file: MediaFile) -> URL {
        directory.appendingPathComponent(file.fileName)
    }

    func save(_ data: Data, as file: MediaFile) throws {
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
    func write(_ target: URL, size: UInt64, replacing: Bool = false, read: (Int) throws -> Data) throws {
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
        }
        try output.close()
        guard try session.read() == key else { throw JournalFailure.busy }
        if replacing, fm.fileExists(atPath: target.path) {
            _ = try FileFrames.regularSize(target)
            _ = try fm.replaceItemAt(target, withItemAt: temp, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: temp, to: target)
        }
    }

    func digest(_ source: URL) throws -> SHA256.Digest {
        var hash = SHA256()
        try withInput(source) { size, read in
            try FileFrames.chunks(size) { hash.update(data: try read($0)) }
        }
        return hash.finalize()
    }

    /// Offline migration includes attachments not yet referenced by the index.
    func copyContents(to target: MediaVault) throws {
        let fm = FileManager.default
        do {
            guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw JournalFailure.invalid }
        } catch CocoaError.fileReadNoSuchFile { return }
        for source in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            try Task.checkCancellation()
            // A terminated write was never an attachment or bound to this temporary name.
            let stem = source.deletingPathExtension().lastPathComponent
            if stem.hasPrefix("."), source.pathExtension == "partial",
               UUID(uuidString: String(stem.dropFirst())) != nil { continue }
            let destination = target.directory.appending(path: source.lastPathComponent)
            var hash = SHA256()
            try withInput(source) { size, read in
                try target.write(destination, size: size) { count in
                    let bytes = try read(count)
                    hash.update(data: bytes)
                    return bytes
                }
            }
            guard try target.digest(destination) == hash.finalize() else { throw JournalFailure.invalid }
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
