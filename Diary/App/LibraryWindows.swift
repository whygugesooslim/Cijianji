import Combine
import DiaryDomain
import SwiftUI

// One process owns the library and its credentials. A scene owns its reader,
// including its navigation, layout and bitmap preparation.
@MainActor @Observable
final class LibraryWindows: LockPresentation {
    let lock: PrivacyLock
    let skyHistory = SkyHistory()
    @ObservationIgnored private var books = [UUID: Notebook]()
    @ObservationIgnored private var writer: Notebook?
    @ObservationIgnored private var sync: FolderSync?
    @ObservationIgnored private var opening: Task<JournalStore, Error>?
    @ObservationIgnored private var finishing: Task<Void, Error>?
    // PrivacyLock holds only a weak presentation. Keep a failed draft alive
    // after its window disappears, without making it the next visible desk.
    @ObservationIgnored private var capture: Notebook?
    @ObservationIgnored private var retiringDesk: Task<Void, Error>?
    @ObservationIgnored private var arrival: String?
    @ObservationIgnored private var starting = false
    @ObservationIgnored private var scenes = [UUID: String]()
    @ObservationIgnored private var sceneEvents: AnyCancellable?
    @ObservationIgnored private var resourceEvents: AnyCancellable?
    private(set) var limited = ResourceLimits.current.limited
    @ObservationIgnored private var serviceWindows = Set<UUID>()
    @ObservationIgnored private var deskCycle: Int?
    private(set) var phases = [UUID: ScenePhase]()
    private(set) var front: UUID?
    private(set) var gate: UUID?
    private(set) var watcher: UUID?
    private(set) var settings: UUID?

    init(lock: PrivacyLock = PrivacyLock()) {
        self.lock = lock
        resourceEvents = ResourceLimits.shared.changes.sink { [weak self] in self?.updateResources($0) }
        updateResources(ResourceLimits.current)
    }

    func updateResources(_ state: ResourceLimits.State) {
        DiaryImages.setConstrained(state.limited)
        if state.memoryPressure { SkyCache.trim(background: false) }
        guard limited != state.limited else { return }
        limited = state.limited
        sync?.limited = limited
    }

    private func resumeCheck() {
        // Focus may move before the task runs. Use the current watcher.
        Task { [weak self] in
            guard let self, !limited, !lock.covered, sync?.needsCheck == true,
                  let watcher else { return }
            await books[watcher]?.syncFolder()
        }
    }

    func bind(_ id: UUID, to scene: UIWindowScene) {
        scenes[id] = scene.session.persistentIdentifier
        guard sceneEvents == nil else { return }
        // Two windows can remain active while focus moves between them.
        // A sheet can detach the source; only disconnection retires the editor.
        let center = NotificationCenter.default
        sceneEvents = center.publisher(for: UIScene.didDisconnectNotification)
            .merge(with: center.publisher(for: UIWindow.didBecomeKeyNotification))
            .sink { [weak self] note in
                guard let self, let scene = (note.object as? UIWindowScene) ?? (note.object as? UIWindow)?.windowScene,
                      let id = scenes.first(where: { $0.value == scene.session.persistentIdentifier })?.key else { return }
                if note.name == UIScene.didDisconnectNotification { disconnect(id) }
                else if phases[id] == .active { focus(id) }
            }
    }

    func disconnect(_ id: UUID) {
        releaseSettings(id)
        scenes[id] = nil
        phases[id] = nil
        if front == id { front = phases.first { $0.value == .active }?.key }
        if gate == id {
            if let capture, capture.windowID == id { retireDesk(capture) }
            gate = front ?? phases.keys.first
        }
        updateActivity(id, active: false)
        if let book = books.removeValue(forKey: id), writer === book {
            book.preserveDraft()
            Task {
                guard writer === book else { return }
                do { try await finishWriter() }
                catch { return } // A rejected ticket still belongs to this draft.
                // The remaining reader never left the foreground. Resume the
                // folder pass that was interrupted when writing began.
                if writer == nil, let watcher { await books[watcher]?.syncFolder() }
            }
        }
        if phases.values.allSatisfy({ $0 == .background }) { lock.leave() }
    }

    private func focus(_ id: UUID) {
        front = id
        let hasPage = deskCycle == lock.lockCycle && capture?.page != nil
        let idleGate = gate.flatMap { phases[$0] } == .background && !lock.busy && !hasPage
        if gate == nil || (lock.review == nil && (lock.status == .open || idleGate)) { gate = id }
    }

    func changePhase(_ id: UUID, to phase: ScenePhase, protectedData: Bool) {
        phases[id] = phase
        if phase == .active {
            focus(id)
            lock.activate(protectedData: protectedData)
        } else {
            if front == id { front = phases.first { $0.value == .active }?.key }
            if phases.values.allSatisfy({ $0 == .background }) { lock.leave(protectedData: protectedData) }
            else if front == nil { lock.deactivate() }
        }
    }

    func startIfReady() {
        guard front != nil, UIApplication.shared.isProtectedDataAvailable else { return }
        TransferFile.retryDiscards()
        guard !starting, lock.status == .starting || lock.status == .unavailable else { return }
        starting = true
        Task {
            defer { starting = false }
            await Task.detached { TransferFile.removeAbandoned() }.value
            await lock.start()
        }
    }

    // Join the same opening task even when a second window connects while the
    // first is recovering files. A cancelled scene must not cancel the others.
    private func library(at root: URL, seed: Data?) async throws -> JournalStore {
        if let store = lock.store, sync != nil {
            guard store.folder == root else { throw JournalFailure.busy }
            return store
        }
        if let opening { return try await opening.value }
        let access = lock.access
        guard let generation = access.openID else { throw CancellationError() }
        let task = Task {
            defer { opening = nil }
            let store = try await lock.openLibrary(at: root)
            #if DEBUG && targetEnvironment(simulator)
            if let seed { try await store.seedTestEntries(seed) }
            #endif
            let notice = try await store.receiveWriting()
            guard access.openID == generation, lock.status == .open else { throw CancellationError() }
            lock.store = store
            lock.notebook = self
            sync = FolderSync(store: store)
            sync?.onCheckReady = { [weak self] in self?.resumeCheck() }
            arrival = notice
            return store
        }
        opening = task
        return try await task.value
    }

    func notebook(_ id: UUID, root: URL, locate: Bool, seed: Data? = nil) async throws -> Notebook {
        let store = try await library(at: root, seed: seed)
        guard store.folder == root else { throw JournalFailure.busy }
        guard !Task.isCancelled, lock.status == .open, phases[id] != nil else { throw CancellationError() }
        if let book = books[id], book.store === store { return book }
        let book = Notebook(store: store, locate: locate, windows: self, windowID: id, sync: sync)
        books[id] = book
        book.notice = arrival
        arrival = nil
        return book
    }

    func desk(_ id: UUID, root: URL, key: Data, locate: Bool) async throws -> Notebook {
        let cycle = lock.lockCycle
        func allowed() -> Bool {
            !Task.isCancelled && gate == id && lock.status == .locked && lock.lockCycle == cycle && !lock.busy
        }
        func current() -> Notebook? {
            guard deskCycle == cycle, let capture, capture.windowID == id,
                  !capture.store.media.session.locked else { return nil }
            return capture
        }
        guard allowed() else { throw CancellationError() }
        if let prior = current() { return prior }
        if let capture {
            // A new request may retry a previous failure. Repeated view
            // disappearances alone must never restart a failed submission.
            let closing = retireDesk(capture) ?? submitDesk(capture)
            try await closing.value
            guard allowed() else { throw CancellationError() }
        }
        let store = try await lock.beginWriting(at: root, key: key)
        if !allowed() || capture != nil {
            // Two openings can race. Only the still-current desk is reusable.
            await store.retireWriting()
            guard allowed(), let prior = current() else { throw CancellationError() }
            return prior
        }
        let book = Notebook(store: store, locate: locate, windows: self, windowID: id)
        deskCycle = cycle
        capture = book
        lock.capture = self
        return book
    }

    @discardableResult
    func retireDesk(_ book: Notebook) -> Task<Void, Error>? {
        guard capture === book else { return nil }
        guard deskCycle != nil else { return retiringDesk }
        deskCycle = nil
        book.cancelRead()
        book.concealForLock()
        return submitDesk(book)
    }

    // Authentication must join a close already in progress. A failed
    // authentication attempt alone leaves the current editor usable.
    func commitBeforeReview() async throws {
        if let capture { try await submitDesk(capture).value }
    }

    private func submitDesk(_ book: Notebook) -> Task<Void, Error> {
        if let retiringDesk { return retiringDesk }
        let task = Task {
            defer { retiringDesk = nil }
            try await book.commitBeforeReview()
            capture = nil
            deskCycle = nil
            lock.capture = nil
        }
        retiringDesk = task
        return task
    }

    func updateActivity(_ id: UUID, active: Bool) {
        guard !active || phases[id] != nil else { return }
        if active { serviceWindows.insert(id) }
        else { serviceWindows.remove(id) }
        guard let sync else { return }
        sync.limited = limited
        let anyActive = !serviceWindows.isEmpty
        if sync.active != anyActive { sync.active = anyActive }
        if watcher.map(serviceWindows.contains) != true { watcher = serviceWindows.first }
    }

    // Claim only sensitive forms, before presentation. Reading and ordinary
    // preferences in another window remain available during a draft.
    func claimSettings(_ book: Notebook) -> Bool {
        guard books[book.windowID] === book, !lock.covered else { return false }
        if let writer {
            if writer !== book && !bringForward(writer.windowID, from: book) {
                book.notice = "请先完成另一窗口的书写。"
            }
            return false
        }
        if let settings, settings != book.windowID {
            bringForward(settings, from: book)
            return false
        }
        settings = book.windowID
        return true
    }

    func releaseSettings(_ id: UUID) {
        guard settings == id else { return }
        if let sync, sync.pairing != nil || sync.configuring { sync.cancelPairing() }
        lock.settingUp = false
        settings = nil
    }

    private func scene(_ id: UUID?) -> UIWindowScene? {
        guard let id, let name = scenes[id] else { return nil }
        return UIApplication.shared.connectedScenes.first { $0.session.persistentIdentifier == name } as? UIWindowScene
    }

    // A delayed search or drawer dismissal can finish after focus moved to
    // another scene, or after the lock screen took over this one's keyboard.
    func endEditing(in book: Notebook) {
        let currentDesk = capture === book && deskCycle == lock.lockCycle && lock.review == nil
        guard lock.status == .open ? books[book.windowID] === book : currentDesk else { return }
        scene(book.windowID)?.keyWindow?.endEditing(false)
    }

    @discardableResult
    func bringForward(_ id: UUID?, from book: Notebook? = nil) -> Bool {
        guard let scene = scene(id) else { return false }
        UIApplication.shared.activateSceneSession(for: .init(session: scene.session)) { [weak book] _ in
            book?.notice = "请回到另一个窗口继续。"
        }
        return true
    }

    func claim(_ book: Notebook) async throws {
        if book.store.writing != nil {
            guard lock.status == .locked, gate == book.windowID, capture === book,
                  deskCycle == lock.lockCycle, !lock.busy,
                  !lock.concealed, lock.review == nil else { throw CancellationError() }
            return
        }
        if let settings, settings != book.windowID, bringForward(settings, from: book) {
            throw CancellationError()
        }
        if let writer, writer !== book {
            if books[writer.windowID] == nil {
                // Closing while locked may have deferred the last save.
                do { try await finishWriter() }
                catch is EditConflict {
                    guard self.writer === writer, books[book.windowID] === book, !lock.covered,
                          book.recoverConflict(from: writer) else { throw JournalFailure.busy }
                    self.writer = book
                    throw CancellationError()
                }
            } else if bringForward(writer.windowID, from: book) {
                throw CancellationError()
            }
        }
        guard writer == nil, settings == nil, sync?.configuring != true,
              books[book.windowID] === book, lock.store === book.store,
              !lock.covered else { throw JournalFailure.busy }
        writer = book
    }

    func release(_ book: Notebook) {
        if writer === book { writer = nil }
    }

    func changed(by source: Notebook, entry: JournalEntry? = nil) {
        guard source.store.writing == nil, lock.status == .open else { return }
        for book in books.values where book !== source && book.store === source.store {
            book.receiveChange(entry)
        }
    }

    func concealForLock() {
        skyHistory.clear()
        if let capture { retireDesk(capture) }
        gate = writer.flatMap { books[$0.windowID] == nil ? nil : $0.windowID } ?? front ?? gate
        for book in books.values { book.concealForLock() }
        serviceWindows.removeAll()
        watcher = nil
        if sync?.active == true { sync?.active = false }
    }

    private func finishWriter() async throws {
        if let finishing { return try await finishing.value }
        guard let writer else { return }
        let task = Task {
            defer { finishing = nil }
            try await writer.commitBeforeReview()
        }
        finishing = task
        try await task.value
    }

    func restoreSkyHistory() async {
        if let writer, books[writer.windowID] == nil { try? await finishWriter() }
        for book in books.values { await book.restoreSkyHistory() }
    }

    func prepareReview(_ target: PrivacyLock.Review, validate: () throws -> Void) async throws -> Bool {
        do { try await finishWriter() }
        catch is EditConflict {
            writer?.reportConflict()
            return true
        }
        try validate()
        guard let gate, let book = books[gate] else {
            if let store = lock.store { arrival = try await store.receiveWriting() }
            return false
        }
        let consumed = try await book.prepareReview(target, validate: validate)
        for other in books.values where other !== book {
            try validate()
            do { try await other.refresh() }
            catch {
                try validate()
                other.notice = error.localizedDescription
            }
        }
        return consumed
    }
}
