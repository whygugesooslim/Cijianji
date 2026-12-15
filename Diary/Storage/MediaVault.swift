import Foundation

struct MediaVault: Sendable {
    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    func url(for file: MediaFile) -> URL {
        directory.appendingPathComponent(file.fileName)
    }

    func save(_ data: Data, as file: MediaFile) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url(for: file), options: [.atomic, .completeFileProtection])
    }

    func load(_ file: MediaFile) throws -> Data {
        try Data(contentsOf: url(for: file), options: .mappedIfSafe)
    }

    private var scratch: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("DiaryAudio", isDirectory: true)
    }

    func temporaryURL(extension ext: String) throws -> URL {
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        return scratch.appendingPathComponent(MediaFile(name: "audio." + ext).fileName)
    }

    func commitTemporary(_ input: URL, as file: MediaFile) throws {
        let fm = FileManager.default
        guard input.deletingLastPathComponent().standardizedFileURL.path == scratch.standardizedFileURL.path,
              UUID(uuidString: input.deletingPathExtension().lastPathComponent) != nil,
              try input.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              try input.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw JournalFailure.invalid
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: input.path)
        try fm.moveItem(at: input, to: url(for: file))
    }

    func discardTemporary(_ url: URL) {
        if url.deletingLastPathComponent().standardizedFileURL.path == scratch.standardizedFileURL.path,
           UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
           FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
