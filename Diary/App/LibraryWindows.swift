import Combine
import SwiftUI

// One process owns the library and its credentials. A scene owns its reader,
// including its navigation, layout and bitmap preparation.
@MainActor @Observable
final class LibraryWindows: LockPresentation {
    let lock: PrivacyLock
    @ObservationIgnored private var books = [UUID: Notebook]()
    @ObservationIgnored private var writer: Notebook?
    @ObservationIgnored private var sync: FolderSync?
    @ObservationIgnored private var opening: Task<JournalStore, Error>?
    @ObservationIgnored private var finishing: Task<Void, Error>?
    @ObservationIgnored private var retiringDesk: Task<Void, Never>?
    @ObservationIgnored private var arrival: String?
    @ObservationIgnored private var starting = false
    @ObservationIgnored private var scenes = [UUID: String]()
    @ObservationIgnored private var sceneEvents: AnyCancellable?
    @ObservationIgnored private var serviceWindows = [UUID: Bool]()
    @ObservationIgnored private var deskCycle: Int?
    private(set) var phases = [UUID: ScenePhase]()
    private(set) var front: UUID?
    private(set) var gate: UUID?
    private(set) var watcher: UUID?
    private(set) var settings: UUID?

    init(lock: PrivacyLock = PrivacyLock()) {
        self.lock = lock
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
            if let capture = lock.capture as? Notebook, capture.windowID == id {
                retiringDesk = Task {
                    defer { retiringDesk = nil }
                    await capture.flush()
                    await capture.store.retireWriting()
                }
            }
            gate = front ?? phases.keys.first
        }
        updateActivity(id, active: false, limited: false)
        if let book = books.removeValue(forKey: id), writer === book {
            book.preserveDraft()
            Task {
                guard writer === book else { return }
                do { try await commitBeforeReview() }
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
        let idleGate = gate.flatMap { phases[$0] } == .background && !lock.busy &&
            (lock.capture as? Notebook)?.page == nil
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
            let store = try await Task.detached { try JournalStore(folder: root, access: access) }.value
            #if DEBUG && targetEnvironment(simulator)
            if let seed { try await store.seedTestEntries(seed) }
            #endif
            let notice = try await store.receiveWriting()
            guard access.openID == generation, lock.status == .open else { throw CancellationError() }
            lock.store = store
            lock.notebook = self
            sync = FolderSync(store: store)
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
        await retiringDesk?.value
        guard gate == id, lock.status == .locked else { throw CancellationError() }
        func current() -> Notebook? {
            guard deskCycle == cycle, let prior = lock.capture as? Notebook, prior.windowID == id,
                  !prior.store.media.session.locked else { return nil }
            return prior
        }
        if let prior = current() { return prior }
        let store = try await Task.detached { try WritingInbox.begin(beside: root, publicKey: key) }.value
        guard !Task.isCancelled, gate == id, lock.status == .locked, lock.lockCycle == cycle else {
            await store.retireWriting()
            throw CancellationError()
        }
        if let prior = current() {
            await store.retireWriting()
            return prior
        }
        let book = Notebook(store: store, locate: locate, windows: self, windowID: id)
        deskCycle = cycle
        lock.capture = book
        return book
    }

    func updateActivity(_ id: UUID, active: Bool, limited: Bool) {
        guard !active || phases[id] != nil else { return }
        serviceWindows[id] = active ? limited : nil
        guard let sync else { return }
        let anyActive = !serviceWindows.isEmpty
        if sync.active != anyActive { sync.active = anyActive }
        if anyActive { sync.limited = !serviceWindows.values.contains(false) }
        if watcher.flatMap({ serviceWindows[$0] }) != false {
            // One window still loads the saved link in low power mode.
            watcher = serviceWindows.first { !$0.value }?.key ?? serviceWindows.keys.first
        }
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
        guard lock.status == .open ? books[book.windowID] === book : lock.capture === book && lock.review == nil
        else { return }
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
            guard lock.status == .locked, gate == book.windowID, lock.capture === book,
                  !lock.concealed, lock.review == nil else { throw CancellationError() }
            return
        }
        if let settings, settings != book.windowID, bringForward(settings, from: book) {
            throw CancellationError()
        }
        if let writer, writer !== book {
            if books[writer.windowID] == nil {
                // Closing while locked may have deferred the last save.
                do { try await commitBeforeReview() }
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
        gate = writer.flatMap { books[$0.windowID] == nil ? nil : $0.windowID } ?? front ?? gate
        for book in books.values { book.concealForLock() }
        serviceWindows.removeAll()
        watcher = nil
        if sync?.active == true { sync?.active = false }
    }

    func commitBeforeReview() async throws {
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
        if let writer, books[writer.windowID] == nil { try? await commitBeforeReview() }
        for book in books.values { await book.restoreSkyHistory() }
    }

    func prepareReview(_ target: PrivacyLock.Review, validate: () throws -> Void) async throws -> Bool {
        do { try await commitBeforeReview() }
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
