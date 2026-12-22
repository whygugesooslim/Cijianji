import Foundation

/// Device-local. Never serialize a bookmark into a journal, backup, or shared file.
struct FolderLink: Codable, Equatable, Sendable {
    let bookmark: Data
    let name: String

    #if os(macOS)
    static let create: URL.BookmarkCreationOptions = .withSecurityScope
    static let resolve: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
    #else
    static let create: URL.BookmarkCreationOptions = .minimalBookmark
    static let resolve: URL.BookmarkResolutionOptions = [.withoutUI, .withoutImplicitStartAccessing]
    #endif
}

/// One balanced access per operation or presenter. File-provider URLs never leave this scope.
final class FolderAccess: Sendable {
    private let root: URL
    private let scoped: Bool
    let link: FolderLink

    convenience init(resolving link: FolderLink) throws {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: link.bookmark, options: FolderLink.resolve,
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { throw FolderFailure.access }
        try self.init(url, renewing: stale ? nil : link)
    }

    init(_ url: URL, renewing prior: FolderLink? = nil) throws {
        guard url.isFileURL else { throw FolderFailure.access }
        let started = url.startAccessingSecurityScopedResource()
        do {
            try Self.checkDirectory(url)
            let bookmark = try prior?.bookmark ?? url.bookmarkData(options: FolderLink.create,
                                                                    includingResourceValuesForKeys: nil, relativeTo: nil)
            root = url
            scoped = started
            link = FolderLink(bookmark: bookmark, name: url.lastPathComponent)
        } catch {
            if started { url.stopAccessingSecurityScopedResource() }
            throw FolderFailure.access
        }
    }

    deinit { if scoped { root.stopAccessingSecurityScopedResource() } }

    private static func checkDirectory(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw FolderFailure.access }
    }

    private func coordinate<T>(_ target: URL, writing: Bool, verifying marker: (URL, Data)? = nil,
                               _ body: (URL) throws -> T) throws -> T {
        try Task.checkCancellation()
        let coordinator = NSFileCoordinator()
        var problem: NSError?
        var result: Result<T, Error>?
        func access(_ url: URL) {
            result = Result {
                try Task.checkCancellation()
                try Self.checkDirectory(root)
                guard url.standardizedFileURL.path == target.standardizedFileURL.path else {
                    throw FolderFailure.changedFolder
                }
                return try body(url)
            }
        }
        if let (identity, expected) = marker {
            coordinator.coordinate(readingItemAt: identity, options: .withoutChanges,
                                   writingItemAt: target, options: [], error: &problem) { source, output in
                do {
                    try Task.checkCancellation()
                    try Self.checkDirectory(root)
                    try Self.ready(source)
                    guard source.standardizedFileURL.path == identity.standardizedFileURL.path,
                          try FileFrames.regularSize(source) == expected.count,
                          try Data(contentsOf: source) == expected else { throw FolderFailure.changedFolder }
                    access(output)
                } catch { result = .failure(error) }
            }
        } else if writing {
            coordinator.coordinate(writingItemAt: target, options: [], error: &problem, byAccessor: access)
        } else {
            coordinator.coordinate(readingItemAt: target, options: .withoutChanges, error: &problem, byAccessor: access)
        }
        if let problem { throw problem }
        guard let result else { throw FolderFailure.access }
        return try result.get()
    }

    private static func contents(_ url: URL) throws -> Set<String> {
        let files = try FileManager.default.contentsOfDirectory(atPath: url.path)
        return Set(files.filter { $0 != ".DS_Store" }.map { name in
            // Some providers expose evicted items as .name.icloud during enumeration.
            if name.hasPrefix("."), name.hasSuffix(".icloud") { return String(name.dropFirst().dropLast(7)) }
            return name
        })
    }

    func names() throws -> Set<String> {
        try coordinate(root, writing: false, Self.contents)
    }

    private func child(_ name: String) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0)
        else { throw FolderFailure.invalidObject }
        return root.appendingPathComponent(name, isDirectory: false)
    }

    private static func ready(_ url: URL, requestDownload: Bool = false) throws {
        let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .ubiquitousItemDownloadingStatusKey,
                                                     .ubiquitousItemHasUnresolvedConflictsKey])
        guard info.isSymbolicLink != true, info.ubiquitousItemHasUnresolvedConflicts != true else {
            throw FolderFailure.invalidObject
        }
        if info.ubiquitousItemDownloadingStatus == .notDownloaded {
            guard requestDownload else { throw FolderFailure.waiting }
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
    }

    func read<T>(_ name: String, limit: UInt64, _ body: (URL) throws -> T) throws -> T {
        let file = try child(name)
        // A first-time join has no presenter yet. Let the coordinated read
        // materialize an evicted marker instead of requiring a second selection.
        do { try Self.ready(file, requestDownload: true) }
        catch CocoaError.fileReadNoSuchFile { /* The provider may only expose a placeholder. */ }
        return try coordinate(file, writing: false) { url in
            try Self.ready(url)
            guard try FileFrames.regularSize(url) <= limit else { throw FolderFailure.invalidObject }
            return try body(url)
        }
    }

    /// Recheck the marker under the same coordination as publication. No file is replaced.
    func publish(_ name: String, marker: String, expected: Data?, write: (URL) throws -> Void) throws {
        let file = try child(name)
        let identity = try child(marker)
        // Coordinate the actual new child so a directory presenter sees which file arrived.
        try coordinate(file, writing: true, verifying: expected.map { (identity, $0) }) { target in
            let fm = FileManager.default
            if expected == nil {
                guard name == marker, try Self.contents(root).isEmpty else { throw FolderFailure.occupied }
            }
            guard !fm.fileExists(atPath: target.path) else { throw FolderFailure.exists }
            let temp = root.appendingPathComponent(".\(UUID().uuidString).partial")
            defer { try? fm.removeItem(at: temp) }
            try write(temp)
            try Task.checkCancellation()
            try fm.moveItem(at: temp, to: target)
        }
    }

    @concurrent static func observe(_ link: FolderLink, changed: @Sendable () async -> Void) async throws {
        let access = try FolderAccess(resolving: link)
        let (stream, events) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let presenter = FolderNotice(root: access.root, events: events)
        NSFileCoordinator.addFilePresenter(presenter)
        defer {
            NSFileCoordinator.removeFilePresenter(presenter)
            events.finish()
            withExtendedLifetime(access) {}
        }
        for await _ in stream {
            try await Task.sleep(for: .milliseconds(450))
            try Task.checkCancellation()
            await changed()
        }
    }
}

private final class FolderNotice: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let events: AsyncStream<Void>.Continuation

    init(root: URL, events: AsyncStream<Void>.Continuation) {
        presentedItemURL = root
        self.events = events
        super.init()
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
        presentedItemOperationQueue.qualityOfService = .utility
    }

    func presentedItemDidChange() { events.yield() }
    func presentedSubitemDidAppear(at url: URL) { events.yield() }
    func presentedSubitemDidChange(at url: URL) { events.yield() }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { events.yield() }
    func presentedItemDidMove(to newURL: URL) { events.yield() }
}
