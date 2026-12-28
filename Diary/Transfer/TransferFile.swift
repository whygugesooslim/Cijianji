import Foundation
import Synchronization
#if os(macOS)
import Darwin
#endif

/// Every export and encrypted transfer owns its own temporary directory.
struct TransferFile: Sendable {
    let file: URL
    private let folder: URL
    private static func scratch(in temporary: URL) -> URL {
        #if os(macOS)
        let app = Bundle.main.bundleIdentifier ?? "Cijianji"
        return temporary.appending(path: app + ".DiaryTransfer", directoryHint: .isDirectory)
        #else
        temporary.appending(path: "DiaryTransfer", directoryHint: .isDirectory)
        #endif
    }

    init(name: String, directory: Bool = false, under temporary: URL = URL.temporaryDirectory) throws {
        let root = Self.scratch(in: temporary)
        #if os(macOS)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard Self.isDirectory(root) else { throw CocoaError(.fileWriteNoPermission) }
        #endif
        folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        file = folder.appending(path: name, directoryHint: directory ? .isDirectory : .notDirectory)
        try FileManager.default.createDirectory(at: directory ? file : folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        #if os(macOS)
        do { owner = try Self.claim(folder, creating: true) }
        catch { Self.remove(folder); throw error }
        #endif
    }

    #if os(macOS)
    // Another instance can start while the Save panel still owns this export.
    // The kernel releases the marker lock even if its process is killed.
    private let owner: FileHandle

    private static func isDirectory(_ url: URL) -> Bool {
        let info = try? FileManager.default.attributesOfItem(atPath: url.path)
        return info?[.type] as? FileAttributeType == .typeDirectory
    }

    private static func claim(_ folder: URL, creating: Bool) throws -> FileHandle {
        let marker = folder.appending(path: ".cijian-transfer-v1")
        var flags = O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK
        if creating { flags |= O_CREAT | O_EXCL }
        let fd = Darwin.open(marker.path, flags, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_nlink == 1, info.st_size == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return handle
    }

    static func removeAbandoned(under temporary: URL) {
        let root = scratch(in: temporary)
        guard isDirectory(root),
              let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return }
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent), id.uuidString == folder.lastPathComponent,
                  isDirectory(folder), let lease = try? claim(folder, creating: false) else { continue }
            withExtendedLifetime(lease) { _ = try? FileManager.default.removeItem(at: folder) }
        }
    }
    #endif

    // File protection may prevent removal until the device unlocks. Keep
    // only the UUID folders already relinquished, never rescan live exports.
    private static let deferred = Mutex(Set<URL>())

    private static func remove(_ folder: URL) {
        do { try FileManager.default.removeItem(at: folder) }
        catch CocoaError.fileNoSuchFile { }
        catch { _ = deferred.withLock { $0.insert(folder) } }
    }

    static func retryDiscards() {
        let pending = deferred.withLock {
            let batch = $0
            $0 = []
            return batch
        }
        guard !pending.isEmpty else { return }
        Task.detached(priority: .utility) {
            for folder in pending { remove(folder) }
        }
    }

    func discard() {
        #if os(macOS)
        withExtendedLifetime(owner) { Self.remove(folder) }
        #else
        Self.remove(folder)
        #endif
    }

    func discardInBackground() {
        Task.detached(priority: .utility) { discard() }
    }

    static func removeAbandoned() { _ = cleanAtLaunch }

    // Never sweep active recorders or uploads on a subsequent unlock.
    private static let cleanAtLaunch: Void = {
        #if os(macOS)
        removeAbandoned(under: URL.temporaryDirectory)
        #elseif os(iOS)
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath()
        let root = URL.temporaryDirectory.resolvingSymlinksInPath()
        guard root.lastPathComponent == "tmp", root.deletingLastPathComponent().path == home.path else { return }
        removeAbandoned(under: root)
        #endif
    }()

    #if os(iOS)
    static func removeAbandoned(under temporary: URL) {
        let fm = FileManager.default
        let scratch = Self.scratch(in: temporary)
        let legacyAudio = temporary.appending(path: "DiaryAudio", directoryHint: .isDirectory)
        for folder in [scratch, legacyAudio] {
            guard let info = try? fm.attributesOfItem(atPath: folder.path),
                  info[.type] as? FileAttributeType == .typeDirectory,
                  let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for item in files {
                guard let attrs = try? fm.attributesOfItem(atPath: item.path),
                      let type = attrs[.type] as? FileAttributeType else { continue }
                if folder == scratch {
                    guard type == .typeDirectory, UUID(uuidString: item.lastPathComponent) != nil else { continue }
                } else {
                    guard type == .typeRegular, item.pathExtension == "m4a",
                          UUID(uuidString: item.deletingPathExtension().lastPathComponent) != nil else { continue }
                }
                try? fm.removeItem(at: item)
            }
        }
    }
    #endif
}

// A day or attachment occupies one parent unit. Large files report
// fractional progress as chunks are written, without a second size scan.
extension Progress {
    func transferPart(_ units: Int64) -> Progress {
        let part = Progress(totalUnitCount: units)
        addChild(part, withPendingUnitCount: 1)
        return part
    }
}
