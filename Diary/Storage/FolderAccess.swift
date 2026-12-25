import Foundation
import Synchronization

// Bookmarks and synchronous NSFileCoordinator access can wait on a remote
// provider. Keep them off the Swift cooperative pool, including setup.
@globalActor actor FolderOperations {
    static let shared = FolderOperations()
    private let queue = DispatchSerialQueue(label: "Diary.folder.setup", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
}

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
    // One presenter per local sync session. A second replica observing the
    // same URL must still receive our writes.
    final class Observer: Sendable {
        fileprivate let presenter = Mutex<FolderNotice?>(nil)
    }

    private let observer: Observer?
    private let root: URL
    private let scoped: Bool
    let link: FolderLink

    convenience init(resolving link: FolderLink, observer: Observer? = nil) throws {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: link.bookmark, options: FolderLink.resolve,
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { throw FolderFailure.access }
        try self.init(url, renewing: stale ? nil : link, observer: observer)
    }

    init(_ url: URL, renewing prior: FolderLink? = nil, observer: Observer? = nil) throws {
        self.observer = observer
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
                               deleting: Bool = false,
                               _ body: (URL) throws -> T) throws -> T {
        try Task.checkCancellation()
        let presenter = observer?.presenter.withLock { $0 }
        let local = presenter?.presentedItemURL?.standardizedFileURL.path == root.standardizedFileURL.path
        let coordinator = NSFileCoordinator(filePresenter: local ? presenter : nil)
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
                                   writingItemAt: target, options: deleting ? .forDeleting : [], error: &problem) { source, output in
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

    // Let Foundation prepare one bounded group of reads. Individual
    // accessors still validate the exact URL and provider state.
    func readingBatch<T>(_ names: [String], _ body: () throws -> T) throws -> T {
        try Task.checkCancellation()
        if names.count <= 1 { return try body() }
        let coordinator = NSFileCoordinator()
        var failure: NSError?
        var result: Result<T, Error>?
        let urls = try names.map(child)
        coordinator.prepare(forReadingItemsAt: urls, options: .withoutChanges,
                            writingItemsAt: [], options: [], error: &failure) { done in
            defer { done() }
            result = Result { try body() }
        }
        if let failure { throw failure }
        guard let result else { throw FolderFailure.access }
        return try result.get()
    }

    func names() throws -> Set<String> {
        try coordinate(root, writing: false, Self.contents)
    }

    private func child(_ name: String) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0)
        else { throw FolderFailure.invalidObject }
        return root.appendingPathComponent(name, isDirectory: false)
    }

    private static func ready(_ url: URL, requestDownload: Bool = false, authenticatedMedia: Bool = false) throws {
        let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .ubiquitousItemDownloadingStatusKey,
                                                     .ubiquitousItemHasUnresolvedConflictsKey])
        // Existing media is only accepted after verification against the
        // authenticated snapshot. Never resolve or discard provider versions.
        guard info.isSymbolicLink != true,
              authenticatedMedia || info.ubiquitousItemHasUnresolvedConflicts != true else {
            throw FolderFailure.invalidObject
        }
        if info.ubiquitousItemDownloadingStatus == .notDownloaded {
            guard requestDownload else { throw FolderFailure.waiting }
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            if authenticatedMedia { throw FolderFailure.waiting }
        }
    }

    private static func placeholder(for target: URL) -> URL {
        target.deletingLastPathComponent().appending(path: ".\(target.lastPathComponent).icloud")
    }

    func read<T>(_ name: String, limit: UInt64, acceptingVerifiedMedia: Bool = false,
                 _ body: (URL) throws -> T) throws -> T {
        let file = try child(name)
        // A first-time join has no presenter yet. Let the coordinated read
        // materialize an evicted marker instead of requiring a second selection.
        let media = acceptingVerifiedMedia && name.hasPrefix("media-")
        do { try Self.ready(file, requestDownload: true, authenticatedMedia: media) }
        catch CocoaError.fileReadNoSuchFile {
            if FileManager.default.fileExists(atPath: Self.placeholder(for: file).path) {
                try? FileManager.default.startDownloadingUbiquitousItem(at: file)
                throw FolderFailure.waiting
            }
        }
        return try coordinate(file, writing: false) { url in
            try Self.ready(url, authenticatedMedia: media)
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
            func checkVacancy() throws {
                guard !fm.fileExists(atPath: target.path),
                      !fm.fileExists(atPath: Self.placeholder(for: target).path) else { throw FolderFailure.exists }
            }
            try checkVacancy()
            let temp = root.appendingPathComponent(".\(UUID().uuidString).partial")
            defer { try? fm.removeItem(at: temp) }
            try write(temp)
            try Task.checkCancellation()
            try checkVacancy()
            let presenter = observer?.presenter.withLock { $0 }
            presenter?.publishing(temp, as: name)
            try fm.moveItem(at: temp, to: target)
        }
    }

    func independent(of other: FolderAccess) -> Bool {
        let here = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let there = other.root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return !here.starts(with: there) && !there.starts(with: here)
    }

    // Hold the exact child and folder identity together. Refuse changed
    // versions, evictions and conflicts, even if they retain the same name.
    func retire(_ name: String, stamp: LocalMediaStamp, marker: String, expected: Data,
                checking: () throws -> Void) throws {
        let file = try child(name)
        try coordinate(file, writing: true, verifying: (try child(marker), expected), deleting: true) { target in
            try Self.ready(target)
            guard try LocalMediaStamp(target) == stamp else { throw FolderFailure.waiting }
            try checking()
            try Task.checkCancellation()
            try FileManager.default.removeItem(at: target)
        }
    }

    // A crash can leave publish's hidden staging file behind. Never fetch a
    // placeholder or treat a UUID suffix alone as permission to remove a file.
    func retirePartial(_ name: String, before cutoff: Date, marker: String, expected: Data,
                       checking: () throws -> Void) throws {
        let file = try child(name)
        guard MediaVault.isPartial(file), (try? Self.ready(file)) != nil,
              let stamp = try? LocalMediaStamp(file), stamp.modified < cutoff,
              let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate,
              created < cutoff else { return }
        try coordinate(file, writing: true, verifying: (try child(marker), expected), deleting: true) { target in
            guard (try? Self.ready(target)) != nil, (try? LocalMediaStamp(target)) == stamp else { return }
            let input = try FileHandle(forReadingFrom: target)
            defer { try? input.close() }
            guard let prefix = try input.read(upToCount: 4096),
                  prefix.starts(with: FileFrames.magic) ||
                  (prefix.starts(with: "bplist00".utf8) && prefix.range(of: Data("entry-".utf8)) != nil &&
                   prefix.range(of: SyncCipher.header) != nil) else { return }
            try checking()
            guard (try? LocalMediaStamp(target)) == stamp else { return }
            try FileManager.default.removeItem(at: target)
        }
    }

    func requireUnchanged(_ name: String, stamp: LocalMediaStamp) throws {
        let url = try child(name)
        try Self.ready(url)
        guard try LocalMediaStamp(url) == stamp else { throw FolderFailure.waiting }
    }

    @FolderOperations static func observe(_ link: FolderLink, observer: Observer? = nil,
                                    changed: @Sendable () async -> Void) async throws {
        let access = try FolderAccess(resolving: link)
        let (stream, events) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let presenter = FolderNotice(root: access.root, events: events)
        NSFileCoordinator.addFilePresenter(presenter)
        observer?.presenter.withLock { $0 = presenter }
        defer {
            observer?.presenter.withLock { if $0 === presenter { $0 = nil } }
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

fileprivate final class FolderNotice: NSObject, NSFilePresenter, @unchecked Sendable {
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

    // Some providers still notify the initiating presenter. Match the
    // actual file identity, not a quiet period that could hide a peer edit.
    private let published = Mutex<[String: LocalMediaStamp]>([:])

    func publishing(_ temp: URL, as name: String) {
        guard let stamp = try? LocalMediaStamp(temp) else { return }
        published.withLock {
            if $0.count >= 256 { $0.removeAll(keepingCapacity: true) }
            $0[name] = stamp
        }
    }

    private func changed(_ url: URL) {
        guard !MediaVault.isPartial(url) else { return }
        if let stamp = published.withLock({ $0[url.lastPathComponent] }),
           (try? LocalMediaStamp(url)) == stamp { return }
        events.yield()
    }

    func presentedItemDidChange() { events.yield() }
    func presentedSubitemDidAppear(at url: URL) { changed(url) }
    func presentedSubitemDidChange(at url: URL) { changed(url) }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { changed(newURL) }
    func presentedItemDidMove(to newURL: URL) { events.yield() }
}
