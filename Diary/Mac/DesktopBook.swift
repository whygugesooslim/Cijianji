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
    private(set) var deskPage: JournalEntry?
    var store: JournalStore? { desk ?? library?.store }
    var editing: Bool { session != nil }
    var comparing: Bool { desk == nil && reference != nil && page != nil && reference?.day != page?.day }
    var showingReference = false
    var late = false
    var referenceLate = false
    var menu = false
    var choosingTheme = false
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
    var notice: String? { didSet { textOption = nil } }
    @ObservationIgnored private(set) var textOption: (() -> Void)?
    @ObservationIgnored private(set) var textDismissTitle = "取消"
    @ObservationIgnored private(set) var firstScreen: DesktopFirstScreen?
    private(set) var textOnly = false
    private(set) var textReference = false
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
    @ObservationIgnored private(set) var focusAtStart = false
    var focusBlock: UUID? {
        didSet { focusAtStart = false }
    }
    private(set) var passages: [Passage] = []

    func cancelSearchOpen() {
        if searching { opening?.cancel() }
    }

    func searchHistory() {
        guard desk == nil, !editing, !busy, sheet == nil else { return }
        home()
        menu = false
        searching = true
    }

    func showThemes() {
        guard !busy, sheet == nil, page == nil, desk == nil, peek == nil, !searching else { return }
        menu = false
        level = .home
        choosingTheme = true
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
            guard desk == nil, !editing, library?.claim(self, writing: false) == true else { return }
        } else {
            guard editing else { return }
            rememberSelection()
        }
        menu = false
        sheet = target
    }

    func conceal() {
        firstScreen = nil
        notice = nil
        conflictingDay = nil
        places.forget()
        opening?.cancel()
        pinning?.cancel()
        previewTask?.cancel()
        menu = false
        choosingTheme = false
        sheet = nil
        peek = nil
        choosingPhoto = false
        if desk == nil { editor = nil }
    }

    func preview(_ day: Day?, in store: JournalStore) {
        previewTask?.cancel()
        guard let day, desk == nil, page == nil, !editing, !searching else { peek = nil; return }
        menu = false
        previewTask = Task {
            guard let entry = try? await store.entryForReading(day),
                  !Task.isCancelled, !store.media.session.locked, !entry.isEmpty, page == nil else { return }
            peek = entry
        }
    }

    func read(_ day: Day, in store: JournalStore, late showLate: Bool = false, anniversary origin: Day? = nil,
              textOnly: Bool = false) {
        guard !editing, !busy, desk == nil else { return }
        opening?.cancel()
        previewTask?.cancel()
        menu = false
        // Keep the preview on screen while confirming its current version.
        // Another window may have changed it since the space bar went down.
        opening = Task {
            guard let access = store.media.session.openID, !Task.isCancelled else { return }
            let partial: Bool
            do {
                let entry = try await store.entryForReading(day)
                try Task.checkCancellation()
                guard access == store.media.session.openID, !editing else { return }
                guard let entry, !entry.isEmpty else { peek = nil; return }
                let late = entry.passages.isEmpty || (showLate && !entry.late.isEmpty)
                let parts = late ? entry.late : entry.passages
                let retry = self.textOnly && page?.day == day && self.late == late
                let images = textOnly ? nil : try await prepareImages(parts, for: day, in: store.media,
                                                                      recorded: retry ? nil : parts)
                if images != nil, try await store.entry(day) != entry {
                    if !Task.isCancelled, access == store.media.session.openID {
                        read(day, in: store, late: showLate, anniversary: origin)
                    }
                    return
                }
                guard !Task.isCancelled, access == store.media.session.openID, !editing else { return }
                if let origin, anniversary != origin, Day(.now) != origin { return }
                show(entry, late: showLate, anniversary: origin, images: images, textOnly: textOnly)
                guard images?.unavailable.isEmpty == false else { return }
                partial = true
            } catch JournalFailure.unavailableMedia {
                guard !Task.isCancelled, access == store.media.session.openID else { return }
                partial = false
            } catch {
                if !Task.isCancelled, access == store.media.session.openID { report(error) }
                return
            }
            let previous = page?.day
            notice = DiaryImages.readNotice(day, partial: partial)
            textDismissTitle = partial ? "继续阅读" : "取消"
            textOption = { [weak self] in
                guard let self, self.page?.day == previous, store.media.session.openID == access else { return }
                self.read(day, in: store, late: showLate, anniversary: origin, textOnly: true)
            }
        }
    }

    private func show(_ entry: JournalEntry, late: Bool = false, anniversary: Day? = nil,
                      images: DesktopFirstScreen? = nil, textOnly: Bool = false) {
        if reference?.day == entry.day { unpin() }
        firstScreen = images
        self.textOnly = textOnly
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
        guard desk == nil, !editing else { return }
        opening?.cancel()
        previewTask?.cancel()
        peek = nil
        firstScreen = nil
        textOnly = false
        page = nil
        showingReference = false
        searching = fromSearch
        fromSearch = false
        menu = anniversary != nil && !searching
        anniversary = nil
    }

    func pin(_ day: Day, in store: JournalStore, late showLate: Bool = false) {
        guard desk == nil, !editing, !busy else { return }
        opening?.cancel()
        pinning?.cancel()
        preview(nil, in: store)
        menu = false
        if reference?.day == day { unpin(); return }
        if let page, day == page.day {
            setReference(page, late: late, textOnly: textOnly)
            home()
            return
        }
        pinning = Task {
            do {
                guard let access = store.media.session.openID else { return }
                let entry = try await store.entryForReading(day)
                try Task.checkCancellation()
                guard access == store.media.session.openID, let entry, !entry.isEmpty, page?.day != day else { return }
                setReference(entry, late: showLate, textOnly: false)
                focus = day
            } catch { report(error) }
        }
    }

    private func setReference(_ entry: JournalEntry?, late: Bool, textOnly: Bool) {
        guard let entry, !entry.isEmpty else { unpin(); return }
        reference = entry
        referenceLate = entry.passages.isEmpty || (late && !entry.late.isEmpty)
        textReference = textOnly
    }

    func unpin() {
        pinning?.cancel()
        reference = nil
        referenceLate = false
        textReference = false
        showingReference = false
    }

    var readingDays: [Day] {
        guard let library else { return [] }
        let order = anniversary?.pastYears(in: library.days) ?? library.days
        guard let reference, reference.day != page?.day else { return order }
        return order.filter { $0 != reference.day }
    }

    func step(_ delta: Int) {
        guard desk == nil, !editing, let store, let day = page?.day else { return }
        let days = readingDays
        guard let index = days.firstIndex(of: day) else { return }
        let next = index + delta
        if days.indices.contains(next) { read(days[next], in: store, anniversary: anniversary) }
    }

    func refresh(using store: JournalStore, access: UUID) async throws {
        guard desk == nil else { return }
        if let previous = reference {
            let changed = try await store.entry(previous.day)
            if store.media.session.openID == access, reference == previous, changed != previous {
                setReference(changed, late: referenceLate, textOnly: textReference)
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
                    show(reference, late: referenceLate, textOnly: textReference)
                } else { home() }
            }
        }
    }

    func compose(in library: DesktopLibrary, day: Day? = nil, locked: Bool = false) {
        guard !editing, !busy, sheet == nil, desk == nil || (locked && day == deskPage?.day),
              !library.lock.concealed, locked ? library.lock.status == .locked : !library.lock.covered,
              library.claim(self, writing: true) else { return }
        let cycle = library.lock.lockCycle
        opening?.cancel()
        pinning?.cancel()
        previewTask?.cancel()
        menu = false
        searching = false
        busy = true
        Task {
            defer {
                busy = false
                if !editing && desk == nil { library.release(self) }
            }
            do {
                let destination: JournalStore
                if let desk {
                    destination = desk
                } else if locked {
                    guard let key = library.lock.writingKey else { throw LockIssue.expired }
                    let root = library.root
                    destination = try await Task.detached { try WritingInbox.begin(beside: root, publicKey: key) }.value
                } else {
                    guard !library.lock.covered, let store = library.store else { throw LockIssue.expired }
                    destination = store
                }
                let ticket = try await destination.begin(day)
                do {
                    let images = try await prepareImages(ticket.entry.passages.map(\.groupingPhotos),
                                                         for: ticket.day, in: destination.media, editing: true,
                                                         recorded: ticket.entry.passages)
                    guard cycle == library.lock.lockCycle, !library.lock.concealed,
                          (locked ? library.lock.status == .locked : !library.lock.covered),
                          !Task.isCancelled, self.library != nil else { throw CancellationError() }
                    if locked {
                        desk = destination
                        library.lock.capture = library
                    }
                    enter(ticket, images: images)
                } catch {
                    try await destination.abandonOpening(ticket)
                    if locked && desk == nil { await destination.retireWriting() }
                    throw error
                }
            } catch { report(error) }
        }
    }

    private func enter(_ ticket: EditSession, images: DesktopFirstScreen?) {
        if desk == nil { show(ticket.entry, images: images) }
        else {
            deskPage = ticket.entry
            firstScreen = images
        }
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
        scheduleSave()
    }

    private func scheduleSave() {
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
        if reference?.day == draft.day { setReference(draft, late: referenceLate, textOnly: textReference) }
        if peek?.day == draft.day { peek = draft.isEmpty ? nil : draft }
        if !editing, page?.day == draft.day { page = draft.isEmpty ? nil : draft }
    }

    private func prepareToLeave() async throws {
        guard !busy, store?.media.hasActiveWrites == false else { throw JournalFailure.busy }
        editor?.commitComposition()
        debounce?.cancel()
        busy = true
        await saving?.value
    }

    // Preparing a page cancels the debounce. A failed transition must leave
    // the live editor saving even if the writer never presses another key.
    private func resumeAfterTransition() {
        busy = false
        if editing, revision > saved, !conflicted { scheduleSave() }
    }

    func finish(sealing: Bool = false) async throws {
        guard let ticket = session, let store else { return }
        try await prepareToLeave()
        defer { resumeAfterTransition() }
        let now = Date(), zone = TimeZone.current
        var visible = passages.filter { !$0.isEmpty }
        if visible.isEmpty, !sealing, let draft = try await store.retainedDraftIfExpired(ticket, at: now, zone: zone) {
            visible = draft.passages
        }
        guard let access = store.media.session.openID else { throw CancellationError() }
        let recorded = sealing ? visible : await store.session?.entry.passages
        let images = try await prepareImages(visible, for: ticket.day, in: store.media, recorded: recorded)
        if sealing {
            try await DiaryImages.requireOriginals(visible, failed: images?.unavailable.isEmpty == false, in: store.media)
        }
        guard !Task.isCancelled, store.media.session.openID == access else { throw CancellationError() }
        let entry = try await store.save(passages, in: ticket, revision: revision + 1,
                                         mode: sealing ? .seal : .finish, at: now, zone: zone)
        await leave(with: entry, images: images)
    }

    func changeDay() async throws {
        guard let ticket = session, let store, desk == nil else { return }
        try await prepareToLeave()
        defer { resumeAfterTransition() }
        let day = WritingWindow().other(than: ticket.day)
        let target = try await store.entry(day) ?? JournalEntry(day: day)
        let images = try await prepareImages(target.passages.map(\.groupingPhotos), for: day,
                                             in: store.media, editing: true, recorded: target.passages)
        let change = try await store.changeDay(to: target, from: ticket, parts: passages, revision: revision + 1)
        saved = revision
        confirmRecordings()
        enter(change.next, images: images)
        await library?.refresh()
    }

    func move(_ passage: UUID) async throws {
        guard let ticket = session, let store, desk == nil else { return }
        try await prepareToLeave()
        defer { resumeAfterTransition() }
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
        defer { resumeAfterTransition() }
        if discard { try await store.discardConflictedEdit(ticket) } else { try await store.remove(ticket) }
        await leave(with: nil)
    }

    private func leave(with entry: JournalEntry?, images: DesktopFirstScreen? = nil) async {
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
            // Never put a locked visit in the private reader or navigation
            // history. It may reopen only its own in-memory writing store.
            if let entry, !entry.isEmpty {
                deskPage = entry
                firstScreen = images
                return
            }
            deskPage = nil
            firstScreen = nil
            await isolated.retireWriting()
            library?.lock.capture = nil
            desk = nil
        } else if let entry, !entry.isEmpty { show(entry, images: images) }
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

    func commitForClose() async throws {
        try await finish()
        if desk != nil {
            try await prepareToLeave()
            defer { resumeAfterTransition() }
            await leave(with: nil)
        }
    }

    func saveForClose() async -> Bool {
        guard !busy, !conflicted else { return false }
        await DesktopAudio.finish(in: store)
        do {
            try await commitForClose()
            return !editing && desk == nil
        } catch {
            report(error)
            return false
        }
    }

    func rememberSelection() {
        editor?.commitComposition()
        if let editor, let point = editor.insertion { anchor = point }
        if anchor == nil, let part = passages.last, let block = part.blocks.last(where: { $0.kind == .text }) {
            anchor = InsertionPoint(passageID: part.id, blockID: block.id, offset: block.text.utf16.count)
        }
    }

    private func focusAfterMedia(_ block: UUID, in passage: UUID) {
        anchor = InsertionPoint(passageID: passage, blockID: block, offset: 0)
        focusBlock = block
        focusAtStart = true
    }

    func insert(_ block: DiaryBlock, began: Date, recording: RecordingDraft? = nil) async throws {
        guard let point = anchor, editing, !busy else { throw JournalFailure.busy }
        var next: UUID?
        edit(point.passageID) { next = $0.insert(block, at: point, began: began) }
        guard let next else { throw JournalFailure.busy }
        if let recording { recordings[revision] = recording.folder }
        focusAfterMedia(next, in: point.passageID)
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
        if let next {
            switch command {
            case .insertText(after: true), .joinPrevious: focusAfterMedia(next, in: part)
            default: focusBlock = next
            }
        }
        if let anchor, !passages.contains(where: { $0.blocks.contains(where: { $0.id == anchor.blockID }) }) {
            self.anchor = nil
            editor = nil
        }
    }

    @discardableResult
    func importPhotos(_ urls: [URL], copy: @escaping @MainActor (URL, MediaVault, UUID) async throws -> MediaFile = {
        try await DesktopMedia.importPhoto($0, into: $1, access: $2)
    }) -> Task<Void, Never>? {
        guard !urls.isEmpty, let store, let ticket = session, !busy, !conflicted, !store.media.hasActiveWrites else { return nil }
        rememberSelection()
        let media = store.media
        guard let point = anchor, let access = media.session.openID else { return nil }
        let began = Date()
        media.beginWriteActivity()
        return Task {
            defer { media.endWriteActivity() }
            var batch = PhotoImport(anchor: point, began: began)
            var failure: Error?
            for url in urls {
                guard !Task.isCancelled, session?.id == ticket.id, media.session.openID == access else { return }
                let file: MediaFile
                do { file = try await copy(url, media, access) }
                catch {
                    guard !Task.isCancelled, media.session.openID == access else { return }
                    failure = error
                    continue
                }
                // A slow provider must not move the insertion to the passage
                // the writer has since started editing, or move their caret back.
                let first = batch.tailID == nil
                var attached = false
                if !Task.isCancelled, session?.id == ticket.id, media.session.openID == access, !conflicted {
                    if first, editor?.source.id == point.blockID { editor?.commitComposition() }
                    let cursor = editor == nil ? anchor : editor?.insertion
                    edit(point.passageID) { attached = batch.append(file, to: &$0) }
                    if first, let tail = batch.tailID, cursor?.blockID == point.blockID, cursor?.offset == point.offset {
                        focusAfterMedia(tail, in: point.passageID)
                    }
                }
                guard attached else {
                    try? media.removeOriginal(at: media.url(for: file))
                    if !Task.isCancelled, media.session.openID == access, !conflicted { report(JournalFailure.busy) }
                    return
                }
                // Never roll back an earlier slot if the next download is interrupted.
                let inserted = revision
                await flush()
                guard saved >= inserted else { return }
            }
            if let failure, media.session.openID == access {
                if batch.tailID == nil { report(failure) }
                else { notice = "已留下成功导入的照片，其他照片未能读取。" }
            }
        }
    }
}
