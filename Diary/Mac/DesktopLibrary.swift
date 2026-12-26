import AppKit
import Observation

/// A process owns one library, folder observer and authorization. Documents only
/// own display state. Keep the writer alive until its final save has succeeded.
@MainActor @Observable
final class DesktopLibrary: LockPresentation {
    let lock: PrivacyLock
    let themes = ThemePreferences(defaults: .standard)
    let history = SkyHistory()
    var captureCity = UserDefaults.standard.bool(forKey: "captureCity") {
        didSet { UserDefaults.standard.set(captureCity, forKey: "captureCity") }
    }
    let root: URL
    private(set) var store: JournalStore?
    private(set) var sync: FolderSync?
    private(set) var days: [Day] = []
    private(set) var hours: [Day: Int]?
    private(set) var revision = 0
    private(set) var failure: String?
    private(set) var interrupted = false
    private(set) var writer: DesktopBook?
    private(set) weak var settings: DesktopBook?
    @ObservationIgnored private var books: [UUID: DesktopBook] = [:]
    @ObservationIgnored private var opening = false
    @ObservationIgnored private var refreshTicket = 0
    @ObservationIgnored private var observer: Task<Void, Never>?
    @ObservationIgnored private var watched: FolderLink?
    @ObservationIgnored private var departure: (id: UUID, protected: Bool, returning: Bool)?
    @ObservationIgnored private var maintenance: Task<Void, Never>?

    init(root: URL = URL.applicationSupportDirectory.appending(path: "Notebook", directoryHint: .isDirectory),
         lock: PrivacyLock = PrivacyLock()) {
        self.root = root
        self.lock = lock
        lock.notebook = self
    }

    func attach(_ book: DesktopBook) {
        let returning = books.isEmpty && lock.status != .starting
        books[book.id] = book
        book.library = self
        if returning, NSApp.isActive { activate() }
    }

    func detach(_ book: DesktopBook) {
        if book === settings { settings = nil }
        if book !== writer {
            book.library = nil
            books[book.id] = nil
        }
        guard books.isEmpty else { return }
        // Closing the last window can leave the app active in the menu bar.
        // No writer remains, so there is nothing left to await before locking.
        departure = nil
        sync?.active = false
        watchFolder()
        maintenance?.cancel()
        lock.leave(protectedData: false)
        history.clear()
        SkyCache.trim(background: true)
    }

    func open() async {
        guard !opening else { return }
        opening = true
        defer { opening = false }
        failure = nil
        if lock.status == .starting || lock.status == .unavailable {
            await Task.detached(priority: .utility) { TransferFile.removeAbandoned() }.value
            await lock.start()
        }
        if lock.status == .unavailable { failure = LockIssue.unavailable.localizedDescription }
        guard lock.status == .open, let access = lock.access.openID else { return }
        do {
            if store == nil {
                let session = lock.access, root = root
                let db = try await Task.detached { try JournalStore(folder: root, access: session) }.value
                guard lock.status == .open, access == session.openID else { return }
                lock.store = db
                sync = FolderSync(store: db)
                store = db
            }
            if writer == nil, let report = try await store?.receiveWriting(), access == lock.access.openID {
                front?.notice = report
            }
            guard lock.status == .open, access == lock.access.openID else { return }
            await refresh()
            if !lock.covered { startSync() }
        } catch LibraryProtection.Failure.interruptedEnable {
            interrupted = true
        } catch { failure = error.localizedDescription }
    }

    func resolve(encrypt: Bool) async {
        guard !opening else { return }
        opening = true
        defer { opening = false }
        do {
            let notice = try await lock.resolveInterruptedEnable(in: root, encrypt: encrypt)
            interrupted = false
            front?.notice = notice
            if lock.status == .open { Task { await open() } }
        } catch { failure = error.localizedDescription }
    }

    private var front: DesktopBook? {
        books.values.first { $0.window?.isKeyWindow == true } ?? books.values.first
    }

    func refresh() async {
        guard let store, let access = store.media.session.openID else { return }
        refreshTicket &+= 1
        let ticket = refreshTicket
        do {
            try await store.settle()
            let index = try await store.skyIndex()
            let today = Day(.now)
            let saved = history.access == access ? nil : try await store.skyHistory(today: today)
            guard access == store.media.session.openID, ticket == refreshTicket else { return }
            (days, hours) = index
            if let saved { history.restore(saved, from: store, access: access) }
            history.retain(in: days, pastYears: today.pastYears(in: days), today: today)
            revision &+= 1
            for book in Array(books.values) {
                guard ticket == refreshTicket else { return }
                try await book.refresh(using: store, access: access)
            }
        } catch is CancellationError {} catch { front?.notice = error.localizedDescription }
    }

    func loadHours() async {
        guard let store, hours == nil, let access = lock.access.openID else { return }
        let next = try? await store.cloudHours()
        if access == lock.access.openID, hours == nil { hours = next }
    }

    func claim(_ book: DesktopBook, writing: Bool) -> Bool {
        if let owner = writer ?? settings, owner !== book {
            owner.window?.makeKeyAndOrderFront(nil)
            return false
        }
        guard !lock.busy else { return false }
        if writing {
            guard settings == nil, sync?.configuring != true else { return false }
            writer = book
            maintenance?.cancel()
            sync?.interrupt()
        } else {
            guard writer == nil else { return false }
            settings = book
        }
        return true
    }

    func release(_ book: DesktopBook) {
        if book === writer { writer = nil }
        if book === settings { settings = nil }
        Task { await synchronize() }
    }

    func publish(_ entry: JournalEntry, from source: DesktopBook) {
        if books.values.contains(where: { $0 !== source && $0.searching }) { revision &+= 1 }
        for book in books.values where book !== source { book.receive(entry) }
    }

    func startSync() {
        guard !books.isEmpty, let sync, !lock.covered, lock.status == .open else { return }
        sync.active = true
        sync.limited = ProcessInfo.processInfo.isLowPowerModeEnabled
        Task { await synchronize() }
    }

    func synchronize(manual: Bool = false) async {
        guard let sync, writer == nil, !lock.covered, sync.active else { return }
        await sync.update(manual: manual) { [weak self] in await self?.refresh() }
        watchFolder()
    }

    func watchFolder() {
        let link = sync.flatMap { $0.active && !$0.limited ? $0.link : nil }
        guard link != watched else { return }
        observer?.cancel()
        watched = link
        guard let link, let sync else { return }
        observer = Task { [weak self] in
            do {
                try await FolderAccess.observe(link, observer: sync.observer) { [weak self] in
                    await self?.synchronize()
                }
            } catch {
                guard !Task.isCancelled, let self, watched == link else { return }
                watched = nil
                front?.notice = FolderSync.explanation(error)
            }
        }
    }

    func maintain() {
        guard let store, !lock.covered, writer == nil, settings == nil,
              !ProcessInfo.processInfo.isLowPowerModeEnabled, maintenance == nil else { return }
        maintenance = Task(priority: .utility) { [weak self] in
            defer { self?.maintenance = nil }
            try? await store.prepareIndex()
            if !Task.isCancelled { try? await store.pruneMedia() }
        }
    }

    func deactivate(protected: Bool = true) {
        lock.deactivate()
        sync?.active = false
        watchFolder()
        maintenance?.cancel()
        // Sleep and focus changes can arrive in either order while a save is
        // pending. Keep the earliest departure and never undo a loss of access.
        if departure != nil {
            departure?.returning = false
            if !protected { departure?.protected = false }
            return
        }
        // An authentication dialog can temporarily take key focus.
        guard !lock.busy || !protected else { return }
        guard let writer else { lock.leave(protectedData: protected); return }
        let id = UUID(), left = ContinuousClock.now
        departure = (id, protected, false)
        writer.editor?.commitComposition()
        Task { [weak self] in
            guard let self, departure?.id == id else { return }
            await DesktopAudio.finish(in: writer.store)
            await writer.flush()
            guard let pending = departure, pending.id == id else { return }
            departure = nil
            lock.leave(at: left, protectedData: pending.protected)
            if pending.returning { activate() }
        }
    }

    func activate() {
        guard !books.isEmpty else { return }
        guard departure == nil else { departure?.returning = true; return }
        lock.activate(protectedData: true)
        TransferFile.retryDiscards()
        startSync()
    }

    func lockNow() async {
        guard !lock.busy, lock.enabled, lock.status == .open else { return }
        // The command may come from a different window than the live editor.
        writer?.editor?.commitComposition()
        await DesktopAudio.finish(in: writer?.store)
        await writer?.flush()
        lock.lockNow()
    }

    func concealForLock() {
        sync?.active = false
        watchFolder()
        history.clear()
        for book in books.values { book.conceal() }
        settings = nil
    }

    func commitBeforeReview() async throws { try await writer?.commitForClose() }
    func restoreSkyHistory() async { await refresh() }

    func prepareReview(_ target: PrivacyLock.Review, validate: () throws -> Void) async throws -> Bool {
        await refresh()
        try validate()
        return false
    }
}
