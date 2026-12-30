import AppKit
import DiaryDomain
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
    private var deskCycle: Int?
    var currentDesk: JournalStore? {
        guard let desk, let lock = library?.lock, lock.status == .locked, deskCycle == lock.lockCycle else { return nil }
        return desk
    }
    var store: JournalStore? { desk ?? library?.store }
    var editing: Bool { session != nil }
    var comparing: Bool { desk == nil && reference != nil && page != nil && reference?.day != page?.day }
    var showingReference = false
    // In a wide spread both pages are visible, even if the narrow window last showed the reference.
    var spreadIsSplit = false
    var writingVisible: Bool { editing && (!comparing || !showingReference || spreadIsSplit) }
    var canInsertMedia: Bool {
        writingVisible && !busy && !conflicted && sheet == nil && !choosingPhoto && photoSelection == nil
            && importing == nil && store?.media.hasActiveWrites == false
    }
    private(set) var late = false
    private(set) var referenceLate = false
    var menu = false {
        willSet { if newValue { cancelNavigation() } }
    }
    var choosingTheme = false
    var typing = false
    var searchFocus = 0
    var searching = false {
        willSet { if searching, !newValue { cancelOpening() } }
        didSet { if searching, !oldValue { searchFocus += 1 } }
    }
    var search = ""
    var searchDates: ClosedRange<Day>?
    var selectedResult: Day? {
        didSet { if searching, oldValue != selectedResult { cancelOpening() } }
    }
    var conflictingDay: Day?
    let places = Places()
    @ObservationIgnored private var stamp = PassageStamp()
    var filter = MediaFilter.all
    var fromSearch = false
    var sheet: Sheet?
    var notice: String? { didSet { textOption = nil; textDay = nil } }
    @ObservationIgnored private var textDay: Day?
    @ObservationIgnored private(set) var textOption: (() -> Void)?
    @ObservationIgnored private(set) var textDismissTitle = "取消"
    @ObservationIgnored private(set) var firstScreen: DesktopFirstScreen?
    private(set) var referenceImages: DesktopFirstScreen?
    private(set) var textOnly = false
    private(set) var textReference = false
    var busy = false
    var conflicted = false
    var level = SkyLevel.home {
        willSet { if newValue != level { cancelNavigation() } }
    }
    struct PhotoSelection: Equatable {
        let id = UUID()
        let session: UUID
        let access: UUID
    }
    private(set) var photoSelection: PhotoSelection?
    var choosingPhoto = false
    struct Removal: Equatable {
        let id = UUID()
        let session: UUID
        let access: UUID
        let discard: Bool
    }
    private(set) var removal: Removal?
    @ObservationIgnored private var readRequest = UUID()
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var pinning: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var ending: Task<Void, Error>?
    private(set) var needsUnlockToClose = false
    private var importing: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var progress = DraftProgress()
    @ObservationIgnored private var closeChecks = Set<UUID>()
    @ObservationIgnored private var recordings = [Int: RecordingDraft]()
    @ObservationIgnored weak var editor: DesktopTextView?
    @ObservationIgnored var anchor: InsertionPoint?
    @ObservationIgnored private(set) var focusRange: NSRange?
    var focusBlock: UUID? {
        didSet { focusRange = nil }
    }
    private(set) var passages: [Passage] = []

    private func cancelRead() {
        opening?.cancel()
        opening = nil
        readRequest = UUID()
        if textOption != nil { notice = nil }
    }

    private func cancelNavigation() {
        cancelRead()
        pinning?.cancel()
        previewTask?.cancel()
        peek = nil
    }

    func cancelOpening() {
        guard opening != nil || textOption != nil else { return }
        cancelRead()
        peek = nil
    }

    func searchHistory() {
        guard desk == nil, !editing, !busy, sheet == nil else { return }
        home()
        menu = false
        searching = true
    }

    func showThemes() {
        guard !busy, sheet == nil, page == nil, desk == nil, peek == nil, !searching else { return }
        cancelNavigation()
        menu = false
        level = .home
        choosingTheme = true
    }

    func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        let cycle = library?.lock.lockCycle
        let ticket = session?.id
        Task {
            guard !busy, cycle == library?.lock.lockCycle, ticket == session?.id else { return }
            do { try await operation() }
            catch { if cycle == library?.lock.lockCycle { report(error) } }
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
            cancelNavigation()
        } else {
            guard canInsertMedia else { return }
            rememberSelection()
        }
        menu = false
        sheet = target
    }

    func conceal() {
        needsUnlockToClose = false
        firstScreen = nil
        notice = nil
        conflictingDay = nil
        places.forget()
        cancelNavigation()
        referenceImages = nil
        menu = false
        choosingTheme = false
        sheet = nil
        choosingPhoto = false
        photoSelection = nil
        removal = nil
        editor?.commitComposition()
        if desk == nil, editing, focusBlock == nil, let editor, let range = editor.selectionForLock,
           passages.contains(where: { $0.id == editor.passage && $0.blocks.contains(editor.source) }) {
            focusBlock = editor.source.id
            focusRange = range
            if let point = editor.insertion { anchor = point }
        }
        editor = nil
        importing?.cancel()
        if desk != nil {
            deskPage = nil
            retireExpiredVisit()
        }
    }

    func preview(_ day: Day?, in store: JournalStore) {
        previewTask?.cancel()
        if peek?.day != day { peek = nil }
        guard let day, desk == nil, page == nil, !editing, !searching, !busy, !choosingTheme, sheet == nil,
              self.store === store, let access = store.media.session.openID else { peek = nil; return }
        cancelRead()
        menu = false
        previewTask = Task {
            guard let entry = try? await store.entryForReading(day),
                  !Task.isCancelled, store.media.session.openID == access, !entry.isEmpty, page == nil else { return }
            peek = entry
        }
    }

    func read(_ day: Day, in store: JournalStore, late showLate: Bool = false, anniversary origin: Day? = nil,
              textOnly: Bool = false) {
        guard !editing, !busy, desk == nil, !choosingTheme, sheet == nil, let library, library.store === store,
              let access = store.media.session.openID else { return }
        cancelRead()
        previewTask?.cancel()
        if peek?.day != day { peek = nil }
        menu = false
        let request = ReadingRequest(id: readRequest, access: access, revision: library.revision)
        // Keep the preview visible until the latest version is ready.
        opening = Task {
            defer {
                if request.id == readRequest {
                    opening = nil
                    peek = nil
                }
            }
            @MainActor func current() -> Bool {
                guard !editing, self.library === library else { return false }
                return searching ? request.isCurrent(readRequest, in: store, revision: library.revision)
                                 : request.isSelected(readRequest, in: store)
            }
            let partial: Bool
            do {
                let entry = try await store.entryForReading(day)
                guard current() else { return }
                guard let entry, !entry.isEmpty else { return }
                let (late, parts) = entry.readingPage(late: showLate)
                let target: DesktopPaper.Page = late ? .additional : .original
                let retry = self.textOnly && page?.day == day && self.late == late
                let images: DesktopFirstScreen?
                let failed: Bool
                do {
                    images = textOnly ? nil : try await prepareImages(parts, for: day, in: store.media, page: target,
                                                                      recorded: retry ? nil : parts)
                    failed = false
                } catch JournalFailure.unavailableMedia {
                    images = nil
                    failed = true
                }
                guard current() else { return }
                let prepared = images?.paper ?? paper(for: day, page: target)
                try await prepareReference(beside: day, in: store)
                guard current() else { return }
                // A different window may have refreshed an unrelated date.
                // Reconcile the target instead of losing a pending selection.
                if failed || images != nil || reference != nil || request.revision != library.revision ||
                    prepared != paper(for: day, page: target) {
                    let refreshed = try await store.entry(day)
                    guard current() else { return }
                    if refreshed != entry || prepared != paper(for: day, page: target) || !referenceReady(beside: day) {
                        read(day, in: store, late: showLate, anniversary: origin, textOnly: textOnly)
                        return
                    }
                }
                if let origin, anniversary != origin, Day(.now) != origin { return }
                if !failed {
                    opening = nil
                    show(entry, late: late, anniversary: origin, images: images, textOnly: textOnly)
                    guard images?.unavailable.isEmpty == false else { return }
                }
                partial = !failed
            } catch {
                if current() { report(error) }
                return
            }
            notice = DiaryImages.readNotice(day, partial: partial)
            textDay = day
            textDismissTitle = partial ? "继续阅读" : "取消"
            textOption = { [weak self] in
                guard let self, let library = self.library, library.store === store,
                      request.isSelected(self.readRequest, in: store) else { return }
                self.read(day, in: store, late: showLate, anniversary: origin, textOnly: true)
            }
        }
    }

    func switchPage(reference held: Bool) {
        guard let store, let access = store.media.session.openID, !busy else { return }
        if held, let reference {
            pinning?.cancel()
            let (late, parts) = reference.readingPage(late: !referenceLate)
            guard !textReference, comparing else {
                setReference(reference, late: late, textOnly: textReference)
                return
            }
            pinning = Task {
                do {
                    let prepared = try await referencePreview(reference.day, late: late, parts: parts,
                                                              in: store, access: access)
                    guard comparing, self.reference == reference else { return }
                    setReference(reference, late: late, textOnly: false, prepared: prepared)
                } catch {
                    if !Task.isCancelled, access == store.media.session.openID { report(error) }
                }
            }
        } else if !held, let page {
            read(page.day, in: store, late: !late, anniversary: anniversary, textOnly: textOnly)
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
        self.late = entry.readingPage(late: late).late
        page = entry
        self.anniversary = anniversary
        if let anniversary { library?.history.visit(anniversary) }
        else { focus = entry.day }
        peek = nil
    }

    func home() {
        guard desk == nil, !editing else { return }
        cancelNavigation()
        referenceImages = nil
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
        guard desk == nil, !editing, !busy, !choosingTheme, sheet == nil, self.store === store,
              let access = store.media.session.openID else { return }
        cancelNavigation()
        menu = false
        if reference?.day == day { unpin(); return }
        if let page, day == page.day {
            setReference(page, late: late, textOnly: textOnly)
            home()
            return
        }
        pinning = Task {
            do {
                try Task.checkCancellation()
                guard self.store === store, access == store.media.session.openID else { return }
                let entry = try await store.entryForReading(day)
                try Task.checkCancellation()
                guard self.store === store, access == store.media.session.openID,
                      let entry, !entry.isEmpty, page?.day != day else { return }
                let (late, parts) = entry.readingPage(late: showLate)
                var prepared: DesktopFirstScreen?
                while page != nil {
                    let images = try await referencePreview(day, late: late, parts: parts, in: store, access: access)
                    // Before the pin is installed a concurrent draft doesn't yet reach receive(_:).
                    guard try await store.entry(day) == entry, !Task.isCancelled, self.store === store,
                          access == store.media.session.openID else { return }
                    guard images.paper == paper(for: day, page: images.paper.page, paired: true) else { continue }
                    prepared = images
                    break
                }
                guard page?.day != day else { return }
                setReference(entry, late: late, textOnly: false, prepared: prepared)
                focus = day
            } catch {
                if !Task.isCancelled, access == store.media.session.openID { report(error) }
            }
        }
    }

    private func referencePreview(_ day: Day, late: Bool, parts: [Passage], in store: JournalStore,
                                  access: UUID) async throws -> DesktopFirstScreen {
        guard self.store === store, access == store.media.session.openID else { throw CancellationError() }
        func layout() -> DesktopPaper {
            paper(for: day, page: late ? .additional : .original, paired: true)
        }
        let images: DesktopFirstScreen?
        do {
            images = try await DesktopFirstScreen.prepare(parts, in: store.media, recorded: parts, layout: layout)
        } catch JournalFailure.unavailableMedia where page == nil {
            // The live reference can retry. Its read error must not block a different day's editor.
            images = nil
        }
        try Task.checkCancellation()
        guard self.store === store, access == store.media.session.openID else { throw CancellationError() }
        // A reference with no images above the fold is also ready.
        return images ?? DesktopFirstScreen(paper: layout(), access: access)
    }

    private func referenceReady(beside day: Day) -> Bool {
        // Once mounted, the reference keeps its own scroll position and thumbnails.
        guard page == nil, let reference, reference.day != day, !textReference else { return true }
        let layout = paper(for: reference.day, page: referenceLate ? .additional : .original, paired: true)
        return referenceImages?.paper == layout && referenceImages?.access == store?.media.session.openID
    }

    private func prepareReference(beside day: Day, in store: JournalStore) async throws {
        guard let access = store.media.session.openID else { throw CancellationError() }
        while !referenceReady(beside: day), let held = reference {
            let (late, parts) = held.readingPage(late: referenceLate)
            let prepared = try await referencePreview(held.day, late: late, parts: parts, in: store, access: access)
            guard reference == held, referenceLate == late, !textReference else { continue }
            referenceImages = prepared
        }
    }

    private func setReference(_ entry: JournalEntry?, late: Bool, textOnly: Bool, prepared: DesktopFirstScreen? = nil) {
        guard let entry, !entry.isEmpty else { unpin(); return }
        let selected = entry.readingPage(late: late).late
        if reference == entry, selected == referenceLate, textOnly == textReference, prepared == nil { return }
        pinning?.cancel()
        referenceImages = prepared
        reference = entry
        referenceLate = selected
        textReference = textOnly
    }

    func unpin() {
        pinning?.cancel()
        referenceImages = nil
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
        if needsUnlockToClose, store.media.session.openID == access {
            needsUnlockToClose = false
            if conflicted { report(EditConflict()) }
        }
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
                updatePage(changed)
            }
        }
    }

    // Receiving a draft and a full library refresh must keep the same paper
    // visible. Neither should replay an anniversary visit or move the focus.
    private func updatePage(_ changed: JournalEntry?) {
        firstScreen = nil
        if let textDay, textDay == page?.day { cancelRead() }
        if let changed, !changed.isEmpty {
            late = changed.readingPage(late: late).late
            page = changed
        } else if showingReference, let reference {
            show(reference, late: referenceLate, textOnly: textReference)
        } else { home() }
    }

    func compose(in library: DesktopLibrary, day: Day? = nil, locked: Bool = false) {
        guard !editing, !busy, sheet == nil, desk == nil || (locked && currentDesk != nil && day == deskPage?.day),
              !library.lock.concealed, locked ? library.lock.status == .locked : !library.lock.covered,
              library.claim(self, writing: true) else { return }
        let cycle = library.lock.lockCycle
        cancelNavigation()
        menu = false
        searching = false
        busy = true
        Task {
            defer {
                busy = false
                if !editing && desk == nil { library.release(self) }
                retireExpiredVisit()
            }
            do {
                let destination: JournalStore
                if let desk {
                    destination = desk
                } else if locked {
                    guard let key = library.lock.writingKey else { throw LockIssue.expired }
                    destination = try await library.lock.beginWriting(at: library.root, key: key)
                } else {
                    guard !library.lock.covered, let store = library.store else { throw LockIssue.expired }
                    destination = store
                }
                let ticket = try await destination.begin(day)
                do {
                    let parts = ticket.entry.passages.map(\.groupingPhotos)
                    var images: DesktopFirstScreen?
                    repeat {
                        images = try await prepareImages(parts, for: ticket.day, in: destination.media, page: .writing,
                                                         recorded: ticket.entry.passages)
                        guard !locked, reference != nil else { break }
                        let prepared = images?.paper ?? paper(for: ticket.day, page: .writing)
                        try await prepareReference(beside: ticket.day, in: destination)
                        guard cycle == library.lock.lockCycle else { throw CancellationError() }
                        if prepared == paper(for: ticket.day, page: .writing) { break }
                    } while true
                    guard cycle == library.lock.lockCycle, !library.lock.concealed,
                          (locked ? library.lock.status == .locked : !library.lock.covered),
                          !Task.isCancelled, self.library != nil else { throw CancellationError() }
                    if locked {
                        // Another window can start authentication while we open
                        // the temporary store, before capture has an owner.
                        guard !library.lock.busy else { throw CancellationError() }
                        deskCycle = cycle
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
        removal = nil
        if session != nil { places.forget() }
        stamp = PassageStamp()
        if desk == nil { show(ticket.entry, images: images) }
        else {
            deskPage = ticket.entry
            firstScreen = images
        }
        session = ticket
        typing = false
        passages = ticket.entry.passages.map(\.groupingPhotos) + [Passage()]
        firstScreen?.unavailable.forEach(ticket.imageFailures.record)
        progress = DraftProgress()
        closeChecks.removeAll()
        conflicted = false
        anchor = nil
        focusBlock = passages.last?.blocks.last?.id
    }

    func markStart(at time: Date, zone: TimeZone = .current) {
        guard let ticket = session?.id, let id = anchor?.passageID,
              passages.contains(where: { $0.id == id && $0.beganAt == nil }) else { return }
        captureCity(stamp.begin(id, in: ticket, at: time, zone: zone))
    }

    func discardMark(at time: Date) {
        if stamp.discard(at: time) { places.forget() }
        retireExpiredVisit()
    }

    private func captureCity(_ start: PassageStamp.Start?) {
        guard let start, desk == nil, library?.captureCity == true else { return }
        places.capture(for: start.passage) { [weak self] city in
            guard let self, stamp.receive(city, for: start, in: session?.id, passages: passages) != nil else { return }
            edit(start.passage) { $0.city = city }
        }
    }

    func specify(_ id: UUID, city: String, place: String) {
        edit(id) { stamp.specify(&$0, city: city, place: place) }
    }

    func edit(_ id: UUID, change: (inout Passage) -> Void) {
        guard let ticket = session?.id, !busy, let i = passages.firstIndex(where: { $0.id == id }) else { return }
        var part = passages[i]
        change(&part)
        let prior = passages[i]
        guard part != prior else { return }
        captureCity(stamp.apply(to: &part, previous: prior, in: ticket, at: .now))
        passages[i] = part
        progress.revision += 1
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
        guard !conflicted, progress.needsSave(busy: busy), let ticket = session, let store else { return }
        let task = Task {
            defer { saving = nil }
            while !conflicted, progress.needsSave(busy: busy), !store.media.session.locked {
                let number = progress.revision
                do {
                    let draft = try await store.save(passages, in: ticket, revision: number, mode: .draft)
                    guard session?.id == ticket.id else { return }
                    progress.saved = number
                    confirmRecordings()
                    if desk == nil { library?.publish(draft, from: self) }
                } catch {
                    guard session?.id == ticket.id else { return }
                    if number != progress.revision, !(error is EditConflict) { continue }
                    report(error)
                    return
                }
            }
        }
        saving = task
        await task.value
        // Only a successful save of new input earns another retirement attempt.
        if session?.id == ticket.id, progress.saved == progress.revision { retireExpiredVisit() }
    }

    func receive(_ draft: JournalEntry) {
        guard desk == nil else { return }
        if reference?.day == draft.day { setReference(draft, late: referenceLate, textOnly: textReference) }
        if peek?.day == draft.day { peek = draft.isEmpty ? nil : draft }
        if !editing, page?.day == draft.day, page != draft { updatePage(draft) }
    }

    private func prepareToLeave(preparingPage: Bool = false) async throws {
        guard !busy, store?.media.hasActiveWrites == false else { throw JournalFailure.busy }
        editor?.commitComposition()
        debounce?.cancel()
        progress.preparingExit = preparingPage
        busy = true
        await saving?.value
    }

    // Preparing a page cancels the debounce. A failed transition must leave
    // the live editor saving even if the writer never presses another key.
    private func resumeAfterTransition() {
        busy = false
        progress.preparingExit = false
        if editing, !conflicted, progress.needsSave(busy: busy) { scheduleSave() }
        retireExpiredVisit()
    }

    func finish(sealing: Bool = false) async throws {
        guard writingVisible else { return }
        guard ending == nil, !busy else { throw JournalFailure.busy }
        try await endVisit(closing: false, sealing: sealing).value
    }

    private func checkOnClose(_ files: [MediaFile], recorded: [Passage]) {
        let known = Dictionary(recorded.flatMap(\.media).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        closeChecks.formIntersection(files.map(\.id))
        for file in files where known[file.id] != file { closeChecks.insert(file.id) }
    }

    private func finishPage(sealing: Bool, closing: Bool) async throws {
        guard let ticket = session, let store else { return }
        try await prepareToLeave(preparingPage: true)
        defer { resumeAfterTransition() }
        if closing, desk == nil, library?.lock.status == .locked {
            // A saved reference alone does not prove that a new original
            // is readable. Retain that check for an authenticated retry.
            checkOnClose(passages.flatMap(\.media), recorded: ticket.entry.passages)
            guard progress.saved == progress.revision, closeChecks.isEmpty, recordings.isEmpty,
                  !conflicted else { throw JournalFailure.busy }
            try await store.releaseLockedEdit(ticket, revision: progress.saved)
            await leave(with: nil)
            return
        }
        guard let access = store.media.session.openID else { throw CancellationError() }
        var layout = paper(for: ticket.day, page: .original)
        let (entry, prepared) = try await progress.finish(passages, in: ticket, store: store, sealing: sealing) {
            if !closing {
                do {
                    let images = try await prepareImages($0.passages.map(\.groupingPhotos), for: ticket.day,
                                                         in: store.media, recorded: $1)
                    layout = images?.paper ?? paper(for: ticket.day, page: .original)
                    return images
                } catch {
                    guard !sealing, desk != nil, currentDesk == nil, progress.saved == progress.revision,
                          !Task.isCancelled else { throw error }
                    // This visit can no longer be displayed. Verify its originals
                    // before handing it off, even those recorded by autosave.
                }
            }
            checkOnClose($0.media, recorded: closing ? $1 : [])
            if !closeChecks.isEmpty {
                do { try await DesktopMedia.checkOriginals($0, ids: closeChecks, in: store.media) }
                catch is CancellationError { throw CancellationError() }
                catch {
                    throw JournalFailure.storage("新增附件暂时无法读取。可补回或移除附件，也可在存稿后点「完成」保留缺件。")
                }
                closeChecks.removeAll()
            }
            return nil
        }
        if closing || (desk != nil && currentDesk == nil) {
            guard session?.id == ticket.id else { return }
            progress.preparingExit = false
            await leave(with: nil)
            return
        }
        let images = await committedImages(prepared, layout: layout, entry: entry, in: store, access: access)
        guard session?.id == ticket.id else { return }
        guard store.media.session.openID == access else { await leave(with: nil); return }
        if let message = entry.retainedDraftNotice(for: passages) { notice = message }
        await leave(with: entry, images: images)
    }

    // A commit can outlast a resize, especially while verifying originals.
    // Never retry the save or leave a committed ticket in the editor.
    private func committedImages(_ prepared: DesktopFirstScreen?, layout: DesktopPaper, entry: JournalEntry,
                                 in store: JournalStore, access: UUID) async -> DesktopFirstScreen? {
        progress.preparingExit = false
        guard access == store.media.session.openID else { return nil }
        guard layout != paper(for: entry.day, page: layout.page) else { return prepared }
        return try? await prepareImages(entry.passages.map(\.groupingPhotos), for: entry.day, in: store.media,
                                        page: layout.page, recorded: entry.passages)
    }

    func changeDay() async throws {
        guard let ticket = session, let store, desk == nil else { return }
        try await prepareToLeave(preparingPage: true)
        defer { resumeAfterTransition() }
        guard let access = store.media.session.openID else { throw CancellationError() }
        let day = WritingWindow().other(than: ticket.day)
        let target = try await store.entry(day) ?? JournalEntry(day: day)
        let prepared = try await prepareImages(target.passages.map(\.groupingPhotos), for: day,
                                               in: store.media, page: .writing, recorded: target.passages)
        let layout = prepared?.paper ?? paper(for: day, page: .writing)
        let change = try await store.changeDay(to: target, from: ticket, parts: passages,
                                               revision: progress.revision + 1, access: access)
        #if DEBUG
        DraftProgress.didCommit?()
        #endif
        let images = await committedImages(prepared, layout: layout, entry: change.next.entry, in: store, access: access)
        guard session?.id == ticket.id, store.media.session.openID == access else {
            try? await store.abandonOpening(change.next)
            if session?.id == ticket.id { await leave(with: nil) }
            return
        }
        progress.saved = progress.revision
        confirmRecordings()
        if let message = change.previous.retainedDraftNotice(for: passages) { notice = message }
        enter(change.next, images: images)
        await library?.refresh()
    }

    func move(_ passage: UUID) async throws {
        guard let ticket = session, let store, desk == nil else { return }
        try await prepareToLeave()
        defer { resumeAfterTransition() }
        progress.revision += 1
        let draft = try await store.save(passages, in: ticket, revision: progress.revision, mode: .draft)
        progress.saved = progress.revision
        confirmRecordings()
        library?.publish(draft, from: self)
        let moved = try await store.move(passage, in: ticket)
        session?.entry = moved
        page = moved
        passages = moved.passages.map(\.groupingPhotos) + [Passage()]
        focusBlock = passages.last?.blocks.last?.id
        await library?.refresh()
    }

    func requestRemoval(discard: Bool) {
        guard !busy, desk == nil, let session, let lock = library?.lock, !lock.covered,
              let access = lock.access.openID else { return }
        guard discard == conflicted else {
            if conflicted { report(EditConflict()) }
            return
        }
        removal = Removal(session: session.id, access: access, discard: discard)
    }

    func finishRemoval(_ request: Removal, confirmed: Bool) {
        guard request == removal else { return }
        removal = nil
        guard confirmed else { return }
        run { [self] in
            guard let ticket = session, ticket.id == request.session, let store, desk == nil,
                  library?.lock.covered == false, store.media.session.openID == request.access else { return }
            try await prepareToLeave()
            defer { resumeAfterTransition() }
            if request.discard { try await store.discardConflictedEdit(ticket, access: request.access) }
            else { try await store.remove(ticket, access: request.access) }
            await leave(with: nil)
        }
    }

    private func leave(with entry: JournalEntry?, images: DesktopFirstScreen? = nil) async {
        stamp = PassageStamp()
        places.forget()
        progress.saved = progress.revision
        confirmRecordings()
        let isolated = desk
        removal = nil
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
            if let entry, !entry.isEmpty, currentDesk != nil {
                deskPage = entry
                firstScreen = images
                return
            }
            deskPage = nil
            firstScreen = nil
            await isolated.retireWriting()
            library?.lock.capture = nil
            desk = nil
            deskCycle = nil
        } else if let entry, !entry.isEmpty { show(entry, images: images) }
        else { home() }
        library?.release(self)
        if isolated == nil { await library?.refresh() }
    }

    private func confirmRecordings() {
        for (number, draft) in recordings where number <= progress.saved {
            draft.discard()
            recordings[number] = nil
        }
    }

    // Hide the old visit synchronously. If a write is still settling, its
    // completion retries this handoff. An I/O failure keeps the writer intact
    // so that closing or authenticating can retry without reopening the page.
    private func retireExpiredVisit() {
        guard desk != nil, currentDesk == nil, !busy, ending == nil else { return }
        _ = endVisit(closing: true)
    }

    private func endVisit(closing: Bool, sealing: Bool = false) -> Task<Void, Error> {
        if let ending { return ending }
        let task = Task {
            defer { ending = nil }
            if closing { await DesktopAudio.finish(in: store) }
            if editing {
                try await finishPage(sealing: sealing, closing: closing)
            } else if closing, desk != nil {
                try await prepareToLeave()
                defer { resumeAfterTransition() }
                await leave(with: nil)
            }
        }
        ending = task
        return task
    }

    func commitForClose(afterAuthentication: Bool = false) async throws {
        if let ending {
            let visit = desk
            try await ending.value
            // Done can leave a temporary visit open for reading.
            guard let visit, desk === visit, !editing else { return }
        }
        // An expired, already persisted visit has no visible editor. Once
        // authenticated, let the inbox verify its originals and retain any
        // incomplete visit for recovery instead of blocking the entire library.
        if afterAuthentication, desk != nil, currentDesk == nil, progress.saved == progress.revision {
            closeChecks.removeAll()
        }
        try await endVisit(closing: true).value
    }

    var canClose: Bool { !busy || ending != nil }

    func saveForClose() async -> Bool {
        guard canClose else { return false }
        do {
            if conflicted { throw EditConflict() }
            try await commitForClose()
            return !editing && desk == nil
        } catch {
            if desk == nil, library?.lock.status == .locked { needsUnlockToClose = true }
            else { report(error) }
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

    private func focusAfterMedia(_ block: UUID, in passage: UUID, selection: NSRange = NSRange(location: 0, length: 0)) {
        anchor = InsertionPoint(passageID: passage, blockID: block, offset: NSMaxRange(selection))
        focusBlock = block
        focusRange = selection
    }

    func insert(_ block: DiaryBlock, began: Date, recording: RecordingDraft? = nil) async throws {
        guard let point = anchor, editing, !busy,
              recording != nil || desk == nil || currentDesk != nil else { throw JournalFailure.busy }
        var next: UUID?
        edit(point.passageID) { next = $0.insert(block, at: point, began: began) }
        guard let next else { throw JournalFailure.busy }
        if let recording { recordings[progress.revision] = recording }
        focusAfterMedia(next, in: point.passageID)
        await flush()
    }

    func choosePhotos() {
        guard canInsertMedia, let session, let access = store?.media.session.openID else { return }
        rememberSelection()
        photoSelection = PhotoSelection(session: session.id, access: access)
        choosingPhoto = true
    }

    func finishSelection(_ selection: PhotoSelection?, with result: Result<[URL], Error>?) {
        guard let selection, selection == photoSelection else { return }
        photoSelection = nil
        choosingPhoto = false
        guard let result, let lock = library?.lock, !lock.concealed,
              desk == nil ? !lock.covered : currentDesk != nil,
              selection.session == session?.id, selection.access == store?.media.session.openID else { return }
        do {
            let urls = try result.get()
            if !urls.isEmpty, importPhotos(urls) == nil {
                notice = [notice, "未能加入这次选的照片，请稍后重新选择。"].compactMap { $0 }.joined(separator: "\n")
            }
        } catch { notice = error.localizedDescription }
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
    func importPhotos(_ urls: [URL], zone: TimeZone = .current,
                      copy: @escaping @MainActor (URL, MediaVault, UUID) async throws -> MediaFile = {
        try await DesktopMedia.importPhoto($0, into: $1, access: $2)
    }) -> Task<Void, Never>? {
        guard !urls.isEmpty, canInsertMedia, let store, let ticket = session else { return nil }
        rememberSelection()
        let media = store.media
        guard let point = anchor, let access = media.session.openID,
              desk == nil || currentDesk != nil else { return nil }
        let originalSelection = editor?.selectedRange()
        let began = Date()
        markStart(at: began, zone: zone)
        media.beginWriteActivity()
        importing = Task {
            defer {
                media.endWriteActivity()
                importing = nil
                discardMark(at: began)
            }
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
                    edit(point.passageID) { part in
                        attached = batch.append(file, to: &part)
                        guard first, let tail = batch.tailID, let cursor, cursor.blockID == point.blockID else { return }
                        // The split can move to the end of a composed character. Use the
                        // surviving prefix, not the original offset, as the UTF-16 boundary.
                        let split = part.blocks.first { $0.id == point.blockID }?.text.utf16.count ?? 0
                        let range = editor?.selectedRange() ?? NSRange(location: cursor.offset, length: 0)
                        let end = NSMaxRange(range)
                        if end < split || (end == split && range.length > 0 && range != originalSelection) {
                            anchor = cursor
                            return
                        }
                        // A selection crossing the photo can only keep its trailing part.
                        let start = max(0, range.location - split)
                        focusAfterMedia(tail, in: point.passageID,
                                        selection: NSRange(location: start, length: end - split - start))
                    }
                }
                guard attached else {
                    try? media.removeOriginal(at: media.url(for: file))
                    if !Task.isCancelled, media.session.openID == access, !conflicted { report(JournalFailure.busy) }
                    return
                }
                // Never roll back an earlier slot if the next download is interrupted.
                let inserted = progress.revision
                await flush()
                guard progress.saved >= inserted else { return }
            }
            if let failure, !Task.isCancelled, media.session.openID == access {
                if batch.tailID == nil { report(failure) }
                else { notice = "已留下成功导入的照片，其他照片未能读取。" }
            }
        }
        return importing
    }
}
