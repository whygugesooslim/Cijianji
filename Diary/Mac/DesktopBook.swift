import AppKit
import Observation

@MainActor @Observable
final class DesktopBook {
    enum Sheet: String, Identifiable {
        case settings, library, privacy, drawing, audio
        var id: String { rawValue }
    }
    let id = UUID()
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored weak var library: DesktopLibrary?
    private(set) var page: JournalEntry?
    private(set) var reference: JournalEntry?
    private(set) var peek: JournalEntry?
    private(set) var focus: Day?
    private(set) var anniversary: Day?
    private(set) var session: EditSession?
    private(set) var desk: JournalStore?
    var store: JournalStore? { desk ?? library?.store }
    var editing: Bool { session != nil }
    var comparing: Bool { reference != nil && page != nil && reference?.day != page?.day }
    var showingReference = false
    var late = false
    var menu = false
    var typing = false
    var searching = false {
        willSet { if !newValue { cancelSearchOpen() } }
    }
    var search = ""
    var searchDates: ClosedRange<Day>?
    var selectedResult: Day?
    var conflictingDay: Day?
    let places = Places()
    var filter = MediaFilter.all
    var fromSearch = false
    var sheet: Sheet?
    var notice: String?
    var busy = false
    var conflicted = false
    var level = SkyLevel.home
    var choosingPhoto = false
    var confirmRemove = false
    var confirmDiscard = false
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var pinning: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var saved = 0
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var recordings = [Int: URL]()
    @ObservationIgnored weak var editor: DesktopTextView?
    @ObservationIgnored var anchor: InsertionPoint?
    var focusBlock: UUID?
    private(set) var passages: [Passage] = []

    func cancelSearchOpen() {
        if searching { opening?.cancel() }
    }

    func searchHistory() {
        guard !editing, !busy, sheet == nil else { return }
        home()
        menu = false
        searching = true
    }

    func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        Task {
            guard !busy else { return }
            do { try await operation() }
            catch { report(error) }
        }
    }

    private func report(_ error: Error) {
        if error is CancellationError { return }
        if error is EditConflict { conflicted = true }
        if case JournalFailure.moveConflict(let day) = error { conflictingDay = day }
        notice = error.localizedDescription
    }

    func present(_ target: Sheet) {
        guard !busy else { return }
        if target == .settings || target == .library || target == .privacy {
            guard !editing, library?.claim(self, writing: false) == true else { return }
        } else {
            guard editing else { return }
            rememberSelection()
        }
        menu = false
        sheet = target
    }

    func conceal() {
        places.forget()
        opening?.cancel()
        pinning?.cancel()
        previewTask?.cancel()
        menu = false
        sheet = nil
        peek = nil
        choosingPhoto = false
        if desk == nil { editor = nil }
    }

    func preview(_ day: Day?, in store: JournalStore) {
        previewTask?.cancel()
        guard let day, page == nil, !editing, !searching else { peek = nil; return }
        menu = false
        previewTask = Task {
            guard let entry = try? await store.entryForReading(day),
                  !Task.isCancelled, !store.media.session.locked, !entry.isEmpty, page == nil else { return }
            peek = entry
        }
    }

    func read(_ day: Day, in store: JournalStore, late showLate: Bool = false, anniversary origin: Day? = nil) {
        guard !editing, !busy, desk == nil else { return }
        opening?.cancel()
        previewTask?.cancel()
        menu = false
        // Keep the preview on screen while confirming its current version.
        // Another window may have changed it since the space bar went down.
        opening = Task {
            do {
                guard let access = store.media.session.openID else { return }
                let entry = try await store.entryForReading(day)
                try Task.checkCancellation()
                guard access == store.media.session.openID, !editing else { return }
                guard let entry, !entry.isEmpty else { peek = nil; return }
                if let origin, anniversary != origin, Day(.now) != origin { return }
                show(entry, late: showLate, anniversary: origin)
            } catch { report(error) }
        }
    }

    private func show(_ entry: JournalEntry, late: Bool = false, anniversary: Day? = nil) {
        if searching { fromSearch = true }
        searching = false
        showingReference = false
        self.late = entry.passages.isEmpty || (late && !entry.late.isEmpty)
        page = entry
        self.anniversary = anniversary
        if let anniversary { library?.history.visit(anniversary) }
        else { focus = entry.day }
        peek = nil
    }

    func home() {
        guard !editing else { return }
        opening?.cancel()
        previewTask?.cancel()
        peek = nil
        page = nil
        showingReference = false
        searching = fromSearch
        fromSearch = false
        menu = anniversary != nil && !searching
        anniversary = nil
    }

    func pin(_ day: Day, in store: JournalStore) {
        guard !editing, !busy else { return }
        opening?.cancel()
        pinning?.cancel()
        preview(nil, in: store)
        menu = false
        if reference?.day == day { unpin(); return }
        if let page, day == page.day { reference = page; home(); return }
        pinning = Task {
            do {
                guard let access = store.media.session.openID else { return }
                let entry = try await store.entryForReading(day)
                try Task.checkCancellation()
                guard access == store.media.session.openID, let entry, !entry.isEmpty else { return }
                reference = entry
                focus = day
            } catch { report(error) }
        }
    }

    func unpin() {
        pinning?.cancel()
        reference = nil
        showingReference = false
    }

    var years: [Day] {
        guard let anniversary, let library else { return [] }
        return anniversary.pastYears(in: library.days)
    }

    func step(_ delta: Int) {
        guard !editing, let library, let store, let day = page?.day else { return }
        let days = anniversary == nil ? library.days : years
        guard let index = days.firstIndex(of: day) else { return }
        let next = index + delta
        if days.indices.contains(next) { read(days[next], in: store, anniversary: anniversary) }
    }

    func refresh(using store: JournalStore, access: UUID) async throws {
        guard desk == nil else { return }
        if let previous = reference {
            let changed = try await store.entry(previous.day)
            if store.media.session.openID == access, reference == previous, changed != previous {
                if let changed, !changed.isEmpty { reference = changed }
                else { unpin() }
            }
        }
        if let previous = peek {
            let changed = try await store.entry(previous.day)
            if store.media.session.openID == access, peek == previous, changed != previous {
                peek = changed.flatMap { $0.isEmpty ? nil : $0 }
            }
        }
        if let previous = page, !editing {
            let changed = try await store.entry(previous.day)
            if store.media.session.openID == access, !editing, page == previous, changed != previous {
                if let changed, !changed.isEmpty {
                    // A content update shouldn't re-open the page, move focus
                    // off the reference, or mark an anniversary as read again.
                    late = changed.passages.isEmpty || (late && !changed.late.isEmpty)
                    page = changed
                } else if showingReference, let reference {
                    show(reference)
                } else { home() }
            }
        }
    }

    func compose(in library: DesktopLibrary, day: Day? = nil, locked: Bool = false) {
        guard !editing, !busy, sheet == nil, library.claim(self, writing: true) else { return }
        opening?.cancel()
        pinning?.cancel()
        previewTask?.cancel()
        menu = false
        searching = false
        busy = true
        Task {
            defer {
                busy = false
                if !editing { library.release(self) }
            }
            do {
                let destination: JournalStore
                if locked {
                    guard let key = library.lock.writingKey else { throw LockIssue.expired }
                    let root = library.root
                    destination = try await Task.detached { try WritingInbox.begin(beside: root, publicKey: key) }.value
                } else {
                    guard !library.lock.covered, let store = library.store else { throw LockIssue.expired }
                    destination = store
                }
                let ticket = try await destination.begin(day)
                guard (locked ? library.lock.status == .locked : !library.lock.covered),
                      !Task.isCancelled, self.library != nil else {
                    try await destination.abandonOpening(ticket)
                    throw CancellationError()
                }
                if locked {
                    desk = destination
                    library.lock.capture = library
                }
                enter(ticket)
            } catch { report(error) }
        }
    }

    private func enter(_ ticket: EditSession) {
        if desk == nil { show(ticket.entry) }
        session = ticket
        passages = ticket.entry.passages.map(\.groupingPhotos) + [Passage()]
        revision = 0
        saved = 0
        conflicted = false
        anchor = nil
        focusBlock = passages.last?.blocks.last?.id
    }

    func edit(_ id: UUID, change: (inout Passage) -> Void) {
        guard editing, !busy, let i = passages.firstIndex(where: { $0.id == id }) else { return }
        var part = passages[i]
        change(&part)
        let prior = passages[i]
        guard part != prior else { return }
        let now = Date()
        if prior.beganAt == nil, !part.isEmpty {
            let date = part.beganAt ?? now
            part.beganAt = date
            part.offsetSeconds = TimeZone.current.secondsFromGMT(for: date)
            if desk == nil, library?.captureCity == true {
                places.capture(for: id) { [weak self] city in
                    self?.edit(id) { part in
                        if part.city == nil { part.city = city }
                    }
                }
            }
        }
        if part.beganAt != nil { part.modifiedAt = now.advanced(past: prior.revision) }
        passages[i] = part
        revision += 1
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            await self?.flush()
        }
    }

    func flush() async {
        if let saving { await saving.value; return }
        guard !busy, !conflicted, revision > saved, let ticket = session, let store else { return }
        let task = Task {
            defer { saving = nil }
            while !busy, !conflicted, revision > saved, !store.media.session.locked {
                let number = revision
                do {
                    let draft = try await store.save(passages, in: ticket, revision: number, mode: .draft)
                    guard session?.id == ticket.id else { return }
                    saved = number
                    confirmRecordings()
                    if desk == nil { library?.publish(draft, from: self) }
                } catch {
                    if number != revision, !(error is EditConflict) { continue }
                    report(error)
                    return
                }
            }
        }
        saving = task
        await task.value
    }

    func receive(_ draft: JournalEntry) {
        guard desk == nil else { return }
        if reference?.day == draft.day { reference = draft.isEmpty ? nil : draft }
        if !editing, page?.day == draft.day { page = draft.isEmpty ? nil : draft }
    }

    private func prepareToLeave() async throws {
        guard !busy, store?.media.hasActiveWrites == false else { throw JournalFailure.busy }
        editor?.commitComposition()
        debounce?.cancel()
        busy = true
        await saving?.value
    }

    func finish(sealing: Bool = false) async throws {
        guard let ticket = session, let store else { return }
        try await prepareToLeave()
        defer { busy = false }
        let entry = try await store.save(passages, in: ticket, revision: revision + 1, mode: sealing ? .seal : .finish)
        await leave(with: entry)
    }

    func changeDay() async throws {
        guard let ticket = session, let store, desk == nil else { return }
        try await prepareToLeave()
        defer { busy = false }
        let day = WritingWindow().other(than: ticket.day)
        let target = try await store.entry(day) ?? JournalEntry(day: day)
        let change = try await store.changeDay(to: target, from: ticket, parts: passages, revision: revision + 1)
        saved = revision
        confirmRecordings()
        enter(change.next)
        await library?.refresh()
    }

    func move(_ passage: UUID) async throws {
        guard let ticket = session, let store, desk == nil else { return }
        try await prepareToLeave()
        defer { busy = false }
        revision += 1
        let draft = try await store.save(passages, in: ticket, revision: revision, mode: .draft)
        saved = revision
        confirmRecordings()
        library?.publish(draft, from: self)
        let moved = try await store.move(passage, in: ticket)
        session?.entry = moved
        page = moved
        passages = moved.passages.map(\.groupingPhotos) + [Passage()]
        focusBlock = passages.last?.blocks.last?.id
        await library?.refresh()
    }

    func remove(discard: Bool) async throws {
        guard let ticket = session, let store, desk == nil else { return }
        try await prepareToLeave()
        defer { busy = false }
        if discard { try await store.discardConflictedEdit(ticket) } else { try await store.remove(ticket) }
        await leave(with: nil)
    }

    private func leave(with entry: JournalEntry?) async {
        places.forget()
        saved = revision
        confirmRecordings()
        let isolated = desk
        session = nil
        passages = []
        focusBlock = nil
        anchor = nil
        editor = nil
        conflicted = false
        showingReference = false
        if let isolated {
            await isolated.retireWriting()
            library?.lock.capture = nil
            desk = nil
        } else if let entry, !entry.isEmpty { show(entry) }
        else { home() }
        library?.release(self)
        if isolated == nil { await library?.refresh() }
    }

    private func confirmRecordings() {
        for (number, folder) in recordings where number <= saved {
            try? FileManager.default.removeItem(at: folder)
            recordings[number] = nil
        }
    }

    func saveForClose() async -> Bool {
        guard !busy, !conflicted else { return false }
        await DesktopAudio.finish(in: store)
        do {
            try await finish()
            return !editing
        } catch {
            report(error)
            return false
        }
    }

    func rememberSelection() {
        if let editor, let point = editor.insertion { anchor = point }
        if anchor == nil, let part = passages.last, let block = part.blocks.last {
            anchor = InsertionPoint(passageID: part.id, blockID: block.id, offset: block.text.utf16.count)
        }
    }

    func insert(_ block: DiaryBlock, began: Date, recording: RecordingDraft? = nil) async throws {
        guard let point = anchor, editing, !busy else { throw JournalFailure.busy }
        var next: UUID?
        edit(point.passageID) { next = $0.insert(block, at: point, began: began) }
        guard let next else { throw JournalFailure.busy }
        if let recording { recordings[revision] = recording.folder }
        anchor = InsertionPoint(passageID: point.passageID, blockID: next, offset: 0)
        focusBlock = next
        await flush()
    }

    func choosePhotos() {
        guard editing, !busy else { return }
        rememberSelection()
        choosingPhoto = true
    }

    func arrange(_ part: UUID, _ block: DiaryBlock, _ command: AttachmentEdit) {
        rememberSelection()
        var next: UUID?
        let current = anchor?.blockID
        edit(part) { next = $0.changeAttachment(block.id, command, focused: current) }
        if let next { focusBlock = next }
        if let anchor, !passages.contains(where: { $0.blocks.contains(where: { $0.id == anchor.blockID }) }) {
            self.anchor = nil
            editor = nil
        }
    }

    func importPhotos(_ urls: [URL]) {
        guard !urls.isEmpty, let store, let ticket = session, !busy, !store.media.hasActiveWrites else { return }
        rememberSelection()
        let media = store.media
        guard let access = media.session.openID else { return }
        media.beginWriteActivity()
        Task {
            defer { media.endWriteActivity() }
            do {
                let files = try await DesktopMedia.importPhotos(urls, into: media)
                do {
                    guard session?.id == ticket.id, media.session.openID == access else { throw LockIssue.expired }
                    try await insert(DiaryBlock(kind: .photo, assets: files), began: .now)
                } catch {
                    for file in files { try? media.removeOriginal(at: media.url(for: file)) }
                    throw error
                }
                if files.count < urls.count { notice = "已留下成功导入的照片，其他照片未能读取。" }
            } catch { report(error) }
        }
    }
}
