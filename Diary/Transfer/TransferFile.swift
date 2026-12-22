import Foundation
import Synchronization

/// Every export and encrypted transfer owns its own temporary directory.
struct TransferFile: Sendable {
    let file: URL
    private let folder: URL
    private static var scratch: URL { URL.temporaryDirectory.appending(path: "DiaryTransfer", directoryHint: .isDirectory) }

    init(name: String, directory: Bool = false) throws {
        folder = Self.scratch.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        file = folder.appending(path: name, directoryHint: directory ? .isDirectory : .notDirectory)
        try FileManager.default.createDirectory(at: directory ? file : folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
    }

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

    func discard() { Self.remove(folder) }

    func discardInBackground() {
        Task.detached(priority: .utility) { discard() }
    }

    static func removeAbandoned() { _ = cleanAtLaunch }

    // Never sweep active recorders or uploads on a subsequent unlock.
    private static let cleanAtLaunch: Void = {
        #if os(iOS)
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath()
        let root = URL.temporaryDirectory.resolvingSymlinksInPath()
        guard root.lastPathComponent == "tmp", root.deletingLastPathComponent().path == home.path else { return }
        for folder in [scratch, MediaVault.scratch] {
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
        #endif
    }()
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
