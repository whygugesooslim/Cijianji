import DiaryDomain
import Observation
import UIKit

@MainActor @Observable
final class Notebook {
    struct Revisit {
        enum Source { case home, search }
        let source: Source
        let today: Day
        let bookmark: SkyBookmark?
    }

    let store: JournalStore
    let places = Places()
    let sync: FolderSync
    let windowID: UUID
    @ObservationIgnored private weak var windows: LibraryWindows?
    @ObservationIgnored weak var bodyCursor: InkCursor?
    @ObservationIgnored weak var captionCursor: InkCursor?
    @ObservationIgnored private var readerUpdate: Task<Void, Never>?
    @ObservationIgnored private var refreshing = false
    let skyHistory: SkyHistory
    private(set) var days = [Day]() {
        didSet {
            updatePastYears()
            if oldValue != days { skyHistory.retain(in: days, pastYears: pastYears, today: window.today) }
        }
    }
    private(set) var pastYears = [Day]()
    private(set) var revisit: Revisit?
    private(set) var cloudHours: [Day: Int]?
    private(set) var focus: Day?
    private(set) var page: JournalEntry?
    private(set) var reference: Reference?
    var showingReference = false
    @ObservationIgnored private(set) var referenceImages: FirstScreenImages?
    private(set) var textReading: [Passage]?
    private(set) var firstScreen: FirstScreenImages?
    private(set) var session: EditSession?
    private(set) var passages = [Passage]()
    private(set) var busy = false
    private(set) var returning = false
    @ObservationIgnored var skyOrigin: SkyBookmark?
    @ObservationIgnored private var visibleDays = [Day]()
    @ObservationIgnored private var readRequest = UUID()
    @ObservationIgnored private var readTarget: Day?
    @ObservationIgnored private var readingRevision = 0
    @ObservationIgnored private weak var activeTurn: ReaderTurn?
    private(set) var libraryRevision = 0
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var predictionsPaused = false
    private(set) var window = WritingWindow() {
        didSet { if oldValue.today != window.today { updatePastYears() } }
    }
    private(set) var otherAvailable = false
    private(set) var sealCount = 0
    private(set) var showingLate = false
    struct NoticeAction {
        let title: String
        var dismissTitle = "取消"
        let run: @MainActor (Notebook) -> Void
    }
    var notice: String? { didSet { noticeAction = nil } }
    private(set) var noticeAction: NoticeAction?
    var allowsLocation: Bool { locate }
    private let locate: Bool
    @ObservationIgnored private var progress = DraftProgress()
    @ObservationIgnored private var autosave: Task<Void, Never>?
    @ObservationIgnored private var savingDraft: Task<Void, Never>?
    @ObservationIgnored private var pendingRecording: Recording?
    @ObservationIgnored private var recordingReceipts: [Int: RecordingDraft] = [:]
    @ObservationIgnored private var savingRecording: Task<UUID, Error>?
    @ObservationIgnored private var protection = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var stamp = PassageStamp()
    @ObservationIgnored private(set) var availableSize = CGSize(width: 393, height: 852)
    var viewport: CGSize { PaperMeasure.viewport(availableSize, paired: reference != nil) }
    // A direct opening will retire its own reference only after it succeeds.
    private func viewport(for day: Day, late: Bool) -> CGSize {
        PaperMeasure.contentViewport(availableSize, paired: reference != nil && reference?.day != day, late: late)
    }

    @ObservationIgnored private(set) var displayScale: CGFloat = 3
    @ObservationIgnored private(set) var entryCache: [Day: JournalEntry] = [:]
    @ObservationIgnored private(set) var readingLayouts: [Day: DiaryComposer.ReadingLayout] = [:]
    @ObservationIgnored private var cacheAccess: UUID?
    @ObservationIgnored private var homeTask: Task<Void, Never>?
    @ObservationIgnored private var neighborTask: Task<Void, Never>?

    init(store: JournalStore, locate: Bool = true, windows: LibraryWindows? = nil,
         windowID: UUID = UUID(), sync: FolderSync? = nil) {
        self.store = store
        self.locate = locate
        self.windows = windows
        self.windowID = windowID
        self.sync = sync ?? FolderSync(store: store)
        // A locked writing desk uses the same window coordinator, never the private history.
        if let windows, store.writing == nil { skyHistory = windows.skyHistory }
        else { skyHistory = SkyHistory() }
    }

    var watchesSharedFolder: Bool { windows == nil || windows?.watcher == windowID }
    var receivesReview: Bool { windows == nil || windows?.gate == windowID }
    var receivesShortcuts: Bool { store.writing == nil ? windows == nil || windows?.front == windowID : receivesReview }
    var hasOtherActiveWindows: Bool { windows?.phases.contains { $0.key != windowID && $0.value == .active } == true }
    var ownsSettings: Bool { store.writing == nil && (windows == nil || windows?.settings == windowID) }
    func claimSettings() -> Bool { windows?.claimSettings(self) ?? true }
    func releaseSettings() { if ownsSettings { windows?.releaseSettings(windowID) } }

    func setWindowActivity(active: Bool) {
        guard store.writing == nil else { return }
        if let windows { windows.updateActivity(windowID, active: active) }
        else {
            sync.active = active
            sync.limited = ResourceLimits.current.limited
        }
    }

    // A draft in another window changes the index, but only a change to
    // the selected day invalidates its prepared paper or text-only retry.
    func receiveChange(_ entry: JournalEntry?) {
        guard !writing else { return }
        if let entry, entry.day == reference?.day { updateReference(entry) }
        // An in-flight refresh owns both the index and the open page. If we
        // invalidate its revision we must replace the whole read, even for B
        // arriving while A is waiting for its first image.
        if !refreshing, let entry, page?.day != entry.day, window.today == Day(.now),
           page != nil || days.contains(entry.day) == !entry.isEmpty {
            if entry.day == readTarget {
                readingRevision &+= 1
                if noticeAction != nil { notice = nil }
            }
            let count = days.count
            if entry.isEmpty {
                days.removeAll { $0 == entry.day }
                if focus == entry.day { focus = days.first }
            } else if !days.contains(entry.day) {
                days.insert(entry.day, at: days.firstIndex { $0 < entry.day } ?? days.endIndex)
            }
            activeTurn?.receiveChange(entry.day, orderChanged: days.count != count)
            entryCache[entry.day] = nil
            readingLayouts[entry.day] = nil
            homeTask?.cancel()
            neighborTask?.cancel()
            libraryRevision &+= 1
            if cloudHours != nil { cloudHours?[entry.day] = entry.cloudHour }
            return
        }
        readerUpdate?.cancel()
        cancelRead()
        stopPreloading()
        entryCache.removeAll()
        guard !store.media.session.locked else { return }
        readerUpdate = Task { [weak self] in
            guard let self, !Task.isCancelled, !writing else { return }
            do { try await refresh() }
            catch is CancellationError {}
            catch { if !Task.isCancelled { notice = error.localizedDescription } }
        }
    }

    var writing: Bool { session != nil }
    var visible: [Passage] { textReading ?? (showingLate ? page?.late.map(\.groupingPhotos) ?? [] : passages) }
    var editable: Bool { textReading == nil && page?.editable(in: window) == true }
    var hasContent: Bool { passages.contains { !$0.isEmpty } }

    private func updatePastYears() {
        pastYears = store.writing == nil ? window.today.pastYears(in: days) : []
    }

    // A reader left open over midnight keeps its original month and day.
    var readingDays: [Day] {
        let order = revisit.map { $0.today == window.today ? pastYears : $0.today.pastYears(in: days) } ?? days
        guard let reference, reference.day != page?.day else { return order }
        return order.filter { $0 != reference.day }
    }

    func neighbor(of day: Day, older: Bool) -> Day? {
        let order = readingDays
        guard let i = order.firstIndex(of: day) else { return nil }
        let next = i + (older ? 1 : -1)
        return order.indices.contains(next) ? order[next] : nil
    }

    func updateViewport(size: CGSize, scale: CGFloat) {
        let previous = (availableSize, displayScale)
        if size.width > 0 && size.height > 0 { availableSize = size }
        if scale > 0 { displayScale = scale }
        if previous != (availableSize, displayScale), let page, !writing, !returning {
            activeTurn?.reset()
            readingLayouts.removeAll()
            scheduleNeighborPreload(around: page.day)
        }
    }

    // Only the selected, committed page is held. It has neither an editing
    // ticket nor a second set of library services.
    struct Reference: Equatable {
        let day: Day
        let late: Bool
        let textOnly: Bool
        let passages: [Passage]
    }

    func keepReference() {
        guard let page, store.writing == nil, !writing, !busy, !returning, !store.media.session.locked else { return }
        reference = Reference(day: page.day, late: showingLate, textOnly: textReading != nil, passages: visible)
        referenceImages = nil
        requestClose()
    }

    func dropReference() {
        guard reference != nil else { return }
        reference = nil
        showingReference = false
        referenceImages = nil
        activeTurn?.reset()
        stopPreloading()
        if let page, !writing, !returning { scheduleNeighborPreload(around: page.day) }
    }

    private func updateReference(_ fresh: JournalEntry?) {
        guard let reference else { return }
        guard let fresh, !fresh.isEmpty else { dropReference(); return }
        let (late, source) = fresh.readingPage(late: reference.late)
        let parts = source.map { reference.textOnly ? $0.textForReading : $0.groupingPhotos }
        guard late != reference.late || parts != reference.passages else { return }
        self.reference = Reference(day: fresh.day, late: late, textOnly: reference.textOnly, passages: parts)
        referenceImages = nil
    }

    private func prepareReference(_ reference: Reference) async {
        guard !reference.textOnly, let access = store.media.session.openID else { return }
        let selection = readRequest
        func size() -> CGSize {
            PaperMeasure.contentViewport(availableSize, paired: true, late: reference.late, reference: true)
        }
        let layout = DiaryComposer.ReadingLayout(reference.passages, viewport: size(), scale: displayScale)
        let images = try? await FirstScreenImages.prepare(layout.targets, in: store.media, priority: 3, pin: false,
                                                          recorded: reference.passages)
        guard !Task.isCancelled, store.media.session.openID == access, selection == readRequest,
              self.reference == reference, layout.fits(size(), scale: displayScale) else { return }
        referenceImages = images
    }

    func load() async throws {
        try await refresh()
        focus = days.first
    }

    func askForLocationOnArrival() {
        if locate { places.askOnLaunch() }
    }

    func loadCloudHours() async throws {
        let hours = try await store.cloudHours()
        if !Task.isCancelled, cloudHours == nil { cloudHours = hours }
    }

    func refresh(afterLibraryChange: Bool = false) async throws {
        if afterLibraryChange { windows?.changed(by: self) }
        // Drop the old paper before the first suspension, including an
        // already released swipe or a year queued behind its return glide.
        if !writing && noticeAction != nil { notice = nil }
        activeTurn?.reset()
        stopPreloading()
        entryCache.removeAll()
        libraryRevision &+= 1
        readingRevision &+= 1
        let generation = libraryRevision
        guard let access = store.media.session.openID else { throw CancellationError() }
        refreshing = true
        defer { if generation == libraryRevision { refreshing = false } }
        cacheAccess = access
        func current() -> Bool {
            !Task.isCancelled && generation == libraryRevision && access == store.media.session.openID
        }
        window = WritingWindow()
        try await store.settle()
        let index = try await store.skyIndex()
        guard current() else { return }
        await restoreSkyHistory()
        guard current() else { return }
        (days, cloudHours) = index
        var held: JournalEntry?
        if let day = reference?.day {
            let fresh = try await store.entry(day)
            guard current() else { return }
            if reference?.day == day { updateReference(fresh); held = fresh }
        }
        if let day = page?.day, !writing {
            // A sync can leave a tombstone or remove the row entirely.
            let fresh = try await store.entry(day).flatMap { $0.isEmpty ? nil : $0 }
            guard current(), page?.day == day, !writing else { return }
            entryCache[day] = fresh
            if let fresh, fresh != page {
                let (late, source) = fresh.readingPage(late: showingLate)
                let onlyText = textReading != nil
                let prepared = onlyText ? nil : try await preheatFirstScreen(fresh, late: late,
                                                                              recorded: source)
                guard current(), page?.day == day, !writing else { return }
                // A same-day selection may already have mounted the fresh
                // entry with its own original/late sheet and bitmaps.
                if fresh != page {
                    firstScreen = prepared?.images
                    display(fresh)
                    if onlyText { textReading = source.map(\.textForReading) }
                }
            } else if fresh == nil {
                activeTurn?.reset()
                if showingReference, let reference, let held, held.day == reference.day {
                    revisit = nil
                    firstScreen = referenceImages
                    display(held, late: reference.late)
                    if reference.textOnly { textReading = reference.passages }
                    dropReference()
                } else { display(nil) }
            }
            if let page { scheduleNeighborPreload(around: page.day) }
        }
        if let focus, !days.contains(focus) { self.focus = days.first }
        try await checkOtherDay()
        if page == nil && !writing { scheduleHomePreload() }
    }

    private func checkOtherDay() async throws {
        otherAvailable = false
        guard store.writing == nil, let ticket = session, window.includes(ticket.day),
              let access = store.media.session.openID else { return }
        let other = try await store.entry(window.other(than: ticket.day))
        guard !Task.isCancelled, session?.id == ticket.id, access == store.media.session.openID else { return }
        otherAvailable = other?.sealedAt == nil
    }

    private func display(_ entry: JournalEntry?, late: Bool? = nil, grouped: [Passage]? = nil) {
        textReading = nil
        if let entry, !entry.isEmpty {
            showingLate = entry.readingPage(late: late ?? (showingLate && page?.day == entry.day)).late
            page = entry
            if revisit == nil { focus = entry.day }
            passages = grouped ?? entry.passages.map(\.groupingPhotos)
        } else {
            revisit = nil
            firstScreen = nil
            page = nil
            passages = []
            showingLate = false
            showingReference = false
        }
    }

    // Reading is reversible. Keep the previous page interactive while a
    // missing target is prepared, without borrowing the editor's busy flag.
    func requestRead(_ day: Day, late: Bool = false, containing passage: UUID? = nil, origin: SkyBookmark? = nil,
                     revisit: Revisit? = nil, textOnly: Bool = false,
                     completion: @escaping @MainActor () -> Void = {}) {
        cancelRead()
        let access = store.media.session.openID
        opening = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                guard let access, access == store.media.session.openID else { throw CancellationError() }
                try await open(day, late: late, containing: passage, revisit: revisit, textOnly: textOnly)
                if let origin { skyOrigin = origin }
            } catch is CancellationError { }
            catch {
                if !Task.isCancelled {
                    reportReadFailure(error, day: day, late: late, containing: passage, origin: origin,
                                      revisit: revisit, completion: completion)
                }
            }
            if !Task.isCancelled {
                opening = nil
                completion()
            }
        }
    }

    func reportReadFailure(_ error: Error, day: Day, late: Bool = false, containing passage: UUID? = nil,
                           origin: SkyBookmark? = nil, revisit: Revisit? = nil, partial: Bool = false,
                           completion: @escaping @MainActor () -> Void = {}) {
        guard case JournalFailure.unavailableMedia = error, !writing, !returning,
              let access = store.media.session.openID else { notice = error.localizedDescription; return }
        readTarget = day
        let request = ReadingRequest(id: readRequest, access: access, revision: readingRevision)
        notice = DiaryImages.readNotice(day, partial: partial)
        noticeAction = NoticeAction(title: "只读文字", dismissTitle: partial ? "继续阅读" : "取消") { book in
            guard !book.writing, !book.returning, !book.busy,
                  request.isCurrent(book.readRequest, in: book.store, revision: book.readingRevision) else { return }
            book.requestRead(day, late: late, containing: passage, origin: origin, revisit: revisit,
                             textOnly: true, completion: completion)
        }
    }

    func cancelRead() {
        activeTurn?.reset()
        opening?.cancel()
        opening = nil
        readRequest = UUID()
    }

    func beginTurn(_ turn: ReaderTurn, from day: Day) -> Bool {
        guard page?.day == day, !writing, !busy, !returning, !store.media.session.locked else { return false }
        if activeTurn !== turn {
            cancelRead()
            activeTurn = turn
        }
        return true
    }

    func endTurn(_ turn: ReaderTurn) {
        guard activeTurn === turn else { return }
        activeTurn = nil
        // Discard an unused prepared page. A finished turn may have already
        // issued a new request ID for its text-only retry.
        if turn.incoming?.request.id == readRequest { readRequest = UUID() }
    }

    func read(_ day: Day, late: Bool = false, containing passage: UUID? = nil, revisit: Revisit? = nil) async throws {
        try Task.checkCancellation()
        cancelRead()
        try await open(day, late: late, containing: passage, revisit: revisit)
    }

    private func open(_ day: Day, late: Bool, containing passage: UUID?, revisit: Revisit?,
                      textOnly: Bool = false) async throws {
        guard !writing else { throw JournalFailure.busy }
        if let revisit {
            let continuing = self.revisit?.today == revisit.today
            guard store.writing == nil, (continuing ? readingDays : pastYears).contains(day),
                  continuing || revisit.today == window.today else { throw CancellationError() }
        }
        homeTask?.cancel()
        returning = false
        if page == nil { skyOrigin = nil }
        let prepared = try await prepareReading(day, late: late, containing: passage, textOnly: textOnly)
        if let revisit, self.revisit?.today != revisit.today, revisit.today != Day(.now) {
            throw CancellationError()
        }
        try present(prepared, revisit: revisit)
    }

    /// Dragging can prepare a second, read-only paper without changing the current day.
    struct Reading {
        let entry: JournalEntry
        let late: Bool
        let textOnly: Bool
        let layout: DiaryComposer.ReadingLayout
        let images: FirstScreenImages?
        fileprivate let request: ReadingRequest
    }

    private func layout(for entry: JournalEntry, late: Bool, source: [Passage]) -> DiaryComposer.ReadingLayout {
        let viewport = viewport(for: entry.day, late: late)
        if let cached = readingLayouts[entry.day], cached.fits(viewport, scale: displayScale),
           cached.source == source { return cached }
        return DiaryComposer.ReadingLayout(source, viewport: viewport, scale: displayScale)
    }

    func prepareReading(_ day: Day, late: Bool = false, containing passage: UUID? = nil,
                        textOnly: Bool = false) async throws -> Reading {
        try Task.checkCancellation()
        readRequest = UUID()
        readTarget = day
        let request = readRequest
        guard let access = readingAccess() else { throw CancellationError() }
        func checkRequest() throws {
            try Task.checkCancellation()
            guard !writing, !returning, request == readRequest,
                  access == store.media.session.openID else { throw CancellationError() }
        }
        await JournalFace.prepare([.current])
        while true {
            try checkRequest()
            let generation = readingRevision
            let target: JournalEntry?
            if let cached = entryCache[day] { target = cached }
            else { target = try await store.entryForReading(day) }
            try checkRequest()
            guard generation == readingRevision else { continue }
            guard let entry = target, !entry.isEmpty else { throw JournalFailure.invalid }
            let (useLate, source) = entry.readingPage(late: late, containing: passage)
            let layout = textOnly
                ? DiaryComposer.ReadingLayout(source.map(\.textForReading), viewport: viewport(for: day, late: useLate),
                                               scale: displayScale)
                : layout(for: entry, late: useLate, source: source)
            let held = page == nil ? reference : nil
            func fits() -> Bool {
                generation == readingRevision && (held == nil || held == reference) &&
                    layout.fits(viewport(for: day, late: useLate), scale: displayScale)
            }
            if let held, held.day != day {
                await prepareReference(held)
                try checkRequest()
                guard fits() else { continue }
            }
            let prepared: FirstScreenImages?
            do {
                let retry = textReading != nil && page?.day == day && useLate == showingLate
                prepared = try await FirstScreenImages.prepare(layout.targets, in: store.media, priority: 3,
                                                                pin: activeTurn == nil, recorded: retry ? nil : layout.grouped)
            } catch is CancellationError { throw CancellationError() }
            catch {
                try checkRequest()
                guard fits() else { continue }
                throw JournalFailure.unavailableMedia
            }
            try checkRequest()
            guard fits() else {
                prepared?.clear()
                await JournalFace.prepare([.current])
                continue
            }
            return Reading(entry: entry, late: useLate, textOnly: textOnly, layout: layout,
                           images: prepared, request: ReadingRequest(id: request, access: access, revision: generation))
        }
    }

    func completeTurn(_ reading: Reading, from origin: Day) throws {
        guard page?.day == origin, !busy, readingDays.contains(reading.entry.day) else { throw CancellationError() }
        try present(reading, revisit: revisit)
    }

    func accepts(_ reading: Reading) -> Bool {
        !writing && !returning && reading.request.isCurrent(readRequest, in: store, revision: readingRevision) &&
            reading.layout.fits(viewport(for: reading.entry.day, late: reading.late), scale: displayScale)
    }

    private func present(_ reading: Reading, revisit: Revisit?) throws {
        try Task.checkCancellation()
        guard accepts(reading) else { throw CancellationError() }
        readRequest = UUID()
        let entry = reading.entry
        if reference?.day == entry.day { dropReference() }
        if activeTurn != nil { DiaryImages.trim(keeping: Set(reading.layout.targets.map(\.file.id))) }
        firstScreen = reading.images
        entryCache[entry.day] = entry
        readingLayouts[entry.day] = reading.textOnly ? nil : reading.layout
        self.revisit = revisit
        if let revisit { skyHistory.visit(revisit.today) }
        if let bookmark = revisit?.bookmark {
            skyOrigin = bookmark
            focus = bookmark.day
        }
        showingReference = false
        display(entry, late: reading.late, grouped: reading.late || reading.textOnly ? nil : reading.layout.grouped)
        if reading.textOnly { textReading = reading.layout.grouped }
        if reading.images?.unavailable.isEmpty == false {
            reportReadFailure(JournalFailure.unavailableMedia, day: entry.day, late: reading.late,
                              revisit: revisit, partial: true)
        }
        scheduleNeighborPreload(around: entry.day)
    }

    // A quick lock/reopen can occur between two scene notifications. Verify
    // the cache owner on use as well as clearing eagerly when the lock fires.
    private func readingAccess() -> UUID? {
        let access = store.media.session.openID
        if cacheAccess != access {
            stopPreloading()
            entryCache.removeAll()
            cacheAccess = access
        }
        return access
    }

    private func stopPreloading() {
        homeTask?.cancel()
        homeTask = nil
        neighborTask?.cancel()
        neighborTask = nil
        readingLayouts.removeAll()
    }

    func pausePredictions(_ paused: Bool) {
        predictionsPaused = paused
        if paused {
            stopPreloading()
            entryCache.removeAll()
            if store.media.session.locked {
                referenceImages?.clear()
                referenceImages = nil
                if noticeAction != nil { notice = nil }
                skyHistory.clear()
                cancelRead()
            }
        } else if !writing {
            if let page { scheduleNeighborPreload(around: page.day) }
            else { scheduleHomePreload() }
        }
    }

    func requestClose() {
        guard !writing, !busy else { return }
        cancelRead()
        returning = true
        stopPreloading()
    }

    func close() {
        guard !writing else { return }
        returning = false
        cancelRead()
        stopPreloading()
        display(nil)
        referenceImages = nil
        if !hasOtherActiveWindows { DiaryImages.trim(keeping: [], aggressive: true) }
        scheduleHomePreload()
    }

    func updateVisibleDays(_ visible: [Day]) {
        guard page == nil, !writing, visible != visibleDays else { return }
        visibleDays = Array(visible.prefix(7))
        scheduleHomePreload()
    }

    private func scheduleHomePreload() {
        homeTask?.cancel()
        guard !predictionsPaused, let access = readingAccess() else { entryCache.removeAll(); return }
        // The camera supplies actual dates, including after a distant jump.
        let preferred = window.preferred
        let unique = visibleDays + (visibleDays.contains(preferred) ? [] : [preferred])
        entryCache = entryCache.filter { unique.contains($0.key) }
        homeTask = Task { [weak self] in
            guard let self else { return }
            for day in unique {
                if Task.isCancelled || self.page != nil || self.writing { return }
                if self.entryCache[day] != nil { continue }
                if let entry = try? await self.store.entry(day), !Task.isCancelled, access == self.store.media.session.openID {
                    self.entryCache[day] = entry
                }
            }
        }
    }

    private func scheduleNeighborPreload(around day: Day) {
        neighborTask?.cancel()
        let order = readingDays
        guard !predictionsPaused, let access = readingAccess(), let i = order.firstIndex(of: day) else {
            entryCache.removeAll()
            readingLayouts.removeAll()
            return
        }
        let neighbors = [i + 1, i - 1].filter { order.indices.contains($0) }.map { order[$0] }
        entryCache = entryCache.filter { $0.key == day || neighbors.contains($0.key) }
        readingLayouts = readingLayouts.filter { $0.key == day || neighbors.contains($0.key) }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-DiaryNoGesturePrediction") { return }
        #endif
        neighborTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            // Both text records take precedence over the first photo on
            // either side. A direct tap needs no preceding touch samples.
            for target in neighbors {
                if Task.isCancelled || self.writing { return }
                let entry: JournalEntry?
                if let cached = self.entryCache[target] { entry = cached }
                else { entry = try? await self.store.entry(target) }
                guard !Task.isCancelled, self.store.media.session.openID == access else { return }
                guard let entry, !entry.isEmpty else { continue }
                self.entryCache[target] = entry
            }
            for target in neighbors {
                if Task.isCancelled || self.writing || self.predictionsPaused || self.store.media.session.openID != access { return }
                guard let entry = self.entryCache[target] else { continue }
                let (late, source) = entry.readingPage(late: false)
                let layout = self.layout(for: entry, late: late, source: source)
                self.readingLayouts[target] = layout
                _ = try? await FirstScreenImages.prepare(layout.targets, in: self.store.media, priority: 1)
            }
        }
    }

    // A taller window can expose a row even when the previous screen held no images.
    private struct PreparedPage: WritingPreview {
        let size: CGSize
        let scale: CGFloat
        let face: JournalFace
        var images: FirstScreenImages?
        var unavailable: Set<UUID> { images?.unavailable ?? [] }

        func fits(_ viewport: CGSize, scale: CGFloat) -> Bool {
            size == viewport && self.scale == scale && face == .current
        }
    }

    private func preheatFirstScreen(_ entry: JournalEntry, late: Bool = false,
                                    editing: Bool = false, recorded: [Passage]? = nil) async throws -> PreparedPage {
        let grouped = (late ? entry.late : entry.passages).map(\.groupingPhotos)
        guard let access = store.media.session.openID else { throw CancellationError() }
        // The editor enters at the last paragraph, reading starts at the top.
        // Let the scrolling view handle the half-screen margin once mounted.
        while true {
            try Task.checkCancellation()
            let size = viewport(for: entry.day, late: late)
            var prepared = PreparedPage(size: size, scale: displayScale, face: .current)
            let held = page == nil ? reference : nil
            func fits() -> Bool {
                (held == nil || held == reference) && prepared.fits(viewport(for: entry.day, late: late), scale: displayScale)
            }
            if let held, held.day != entry.day {
                await prepareReference(held)
                try Task.checkCancellation()
                guard access == store.media.session.openID else { throw CancellationError() }
                guard fits() else { continue }
            }
            let targets = DiaryComposer.mediaTargets(in: grouped, width: size.width,
                                                     viewportHeight: size.height, scale: prepared.scale, editing: editing,
                                                     yRange: editing ? nil : 0...size.height)
            do {
                prepared.images = try await FirstScreenImages.prepare(targets, in: store.media, priority: 3, recorded: recorded)
            } catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                guard access == store.media.session.openID else { throw CancellationError() }
                guard fits() else { continue }
                throw error
            }
            try Task.checkCancellation()
            guard access == store.media.session.openID else { throw CancellationError() }
            if fits() { return prepared }
            prepared.images?.clear()
            await JournalFace.prepare([.current])
        }
    }

    func step(older: Bool) async throws {
        guard let day = page?.day, let next = neighbor(of: day, older: older) else { return }
        try await read(next, revisit: revisit)
    }

    func start(_ day: Day? = nil) async throws {
        try await windows?.claim(self)
        defer { if !writing { windows?.release(self) } }
        sync.interrupt()
        cancelRead()
        stopPreloading()
        if page == nil { skyOrigin = nil }
        returning = false
        await JournalFace.prepare([.current])
        guard let access = store.media.session.openID else { throw CancellationError() }
        let ticket = try await store.begin(day)
        do {
            let prepared = try await preheatFirstScreen(ticket.entry, editing: true, recorded: ticket.entry.passages)
            try Task.checkCancellation()
            guard access == store.media.session.openID else { throw CancellationError() }
            if let windows, windows.phases[windowID] == nil { throw CancellationError() }
            firstScreen = prepared.images
        } catch {
            try await store.abandonOpening(ticket)
            if !predictionsPaused {
                if let page { scheduleNeighborPreload(around: page.day) }
                else { scheduleHomePreload() }
            }
            throw error
        }
        enterEditor(ticket)
        try await checkOtherDay()
    }

    private func enterEditor(_ ticket: EditSession) {
        if reference?.day == ticket.day { dropReference() }
        textReading = nil
        revisit = nil
        entryCache.removeAll()
        session = ticket
        page = ticket.entry
        window = WritingWindow()
        showingLate = false
        showingReference = false
        firstScreen?.unavailable.forEach(ticket.imageFailures.record)
        progress = DraftProgress()
        passages = ticket.entry.passages.map(\.groupingPhotos) + [Passage()]
    }

    func markStart(_ id: UUID, at time: Date, zone: TimeZone = .current) {
        guard let ticket = session?.id, passages.contains(where: { $0.id == id && $0.beganAt == nil }) else { return }
        captureCity(stamp.begin(id, in: ticket, at: time, zone: zone))
    }

    private func captureCity(_ start: PassageStamp.Start?) {
        guard let start, locate, UIApplication.shared.applicationState != .background else { return }
        places.capture(for: start.passage) { [weak self] city in
            guard let self, let i = stamp.receive(city, for: start, in: session?.id, passages: passages) else { return }
            var result = passages
            result[i].city = city
            replace(result)
        }
    }

    func discardMark() {
        if stamp.discard() { places.forget() }
    }

    func replace(_ new: [Passage]) {
        guard let ticket = session?.id, !busy, new != passages else { return }
        let now = Date()
        var next = new
        for i in next.indices {
            let id = next[i].id
            let old = passages.first { $0.id == id }
            guard next[i] != old else { continue }
            captureCity(stamp.apply(to: &next[i], previous: old, in: ticket, at: now))
        }
        passages = next
        progress.revision += 1
        autosave?.cancel()
        // A recording can arrive after the scene has already saved its draft.
        if UIApplication.shared.applicationState == .background {
            preserveDraft()
            return
        }
        autosave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            await self?.flush()
        }
    }

    func specify(_ id: UUID, city: String, place: String) {
        guard let i = passages.firstIndex(where: { $0.id == id }) else { return }
        var next = passages
        stamp.specify(&next[i], city: city, place: place)
        replace(next)
    }

    // Keep the original insertion point and protected file across a lock. A
    // draft flush and a review request can both join the same write.
    @MainActor final class Recording {
        let source: RecordingDraft
        let file: MediaFile
        let anchor: InsertionPoint
        let ticket: UUID
        fileprivate var published = false
        fileprivate var tail: UUID?

        init(source: RecordingDraft, file: MediaFile, anchor: InsertionPoint, ticket: UUID) {
            self.source = source
            self.file = file
            self.anchor = anchor
            self.ticket = ticket
        }
    }

    func saveRecording(_ clip: Recording) throws -> Task<UUID, Error> {
        guard session?.id == clip.ticket, !busy,
              pendingRecording == nil || pendingRecording === clip else { throw JournalFailure.busy }
        if let savingRecording { return savingRecording }
        if let tail = clip.tail { return Task { tail } }
        guard let target = passages.first(where: { $0.id == clip.anchor.passageID }),
              target.blocks.contains(where: { $0.id == clip.anchor.blockID && $0.kind == .text })
        else { throw JournalFailure.busy }
        pendingRecording = clip
        let task = Task {
            defer { savingRecording = nil }
            if !clip.published {
                try await clip.source.commit(clip.file, to: store.media)
                clip.published = true
            }
            var next = passages
            let block = DiaryBlock(kind: .audio, assets: [clip.file])
            guard session?.id == clip.ticket, !busy,
                  let index = next.firstIndex(where: { $0.id == clip.anchor.passageID }),
                  let tail = next[index].insert(block, at: clip.anchor, began: clip.source.began)
            else { throw JournalFailure.busy }
            replace(next)
            recordingReceipts[progress.revision] = clip.source
            clip.tail = tail
            pendingRecording = nil
            return tail
        }
        savingRecording = task
        preserveDraft()
        return task
    }

    func discardRecording(_ clip: Recording) {
        guard clip.tail == nil, pendingRecording !== clip || savingRecording == nil else { return }
        if clip.published { try? store.media.removeOriginal(at: store.media.url(for: clip.file)) }
        clip.source.discard()
        if pendingRecording === clip { pendingRecording = nil }
    }

    private func confirmRecordings(through number: Int) {
        for (revision, draft) in recordingReceipts where revision <= number {
            draft.discard()
            recordingReceipts[revision] = nil
        }
    }

    func preserveDraft() {
        guard writing, progress.needsSave(busy: busy, recording: savingRecording != nil) else { return }
        autosave?.cancel()
        guard protection == .invalid else { return }
        protection = UIApplication.shared.beginBackgroundTask(withName: "保存落笔") { [weak self] in
            // UIKit invokes expiration synchronously on the main thread.
            MainActor.assumeIsolated {
                self?.savingRecording?.cancel()
                self?.endProtection()
            }
        }
        Task { await flush() }
    }

    private func endProtection() {
        guard protection != .invalid else { return }
        UIApplication.shared.endBackgroundTask(protection)
        protection = .invalid
    }

    func flush() async {
        if let savingDraft { return await savingDraft.value }
        // Retiring the locked editor and backgrounding can overlap. Both
        // callers must wait for the same final revision before closing.
        let task = Task { await self.flushDraft() }
        savingDraft = task
        await task.value
    }

    private func flushDraft() async {
        defer { savingDraft = nil; endProtection() }
        while let ticket = session, progress.needsSave(busy: busy, recording: savingRecording != nil) {
            if let savingRecording {
                _ = await savingRecording.result
                continue
            }
            guard !store.media.session.locked else { return }
            let number = progress.revision
            do {
                let draft = try await store.save(passages, in: ticket, revision: number, mode: .draft)
                guard session?.id == ticket.id else { return }
                progress.saved = max(progress.saved, number)
                confirmRecordings(through: progress.saved)
                windows?.changed(by: self, entry: draft)
            } catch {
                guard session?.id == ticket.id, !busy else { return }
                if number != progress.revision { continue }
                if error is EditConflict { reportConflict() }
                else { notice = error.localizedDescription }
                return
            }
        }
    }

    // A password prompt may own focus by now. Only settle this paper's fields.
    private func settleComposition() {
        guard writing, !busy else { return }
        bodyCursor?.editor?.settleComposition()
        captionCursor?.editor?.settleComposition()
    }

    func reviewTarget(_ day: Day) -> PrivacyLock.Review {
        settleComposition()
        return .entry(day, passage: passages.first { !$0.isEmpty }?.id)
    }

    // Commit under the cover before switching libraries. A failed final write
    // must leave the live editor in place, even when its autosave was pending.
    func commitBeforeReview() async throws {
        if let clip = pendingRecording { _ = try await saveRecording(clip).value }
        await savingDraft?.value
        guard !busy, !store.media.hasActiveWrites else { throw JournalFailure.busy }
        cancelRead()
        if let ticket = session {
            settleComposition()
            autosave?.cancel()
            let stored = try await store.save(passages, in: ticket, revision: progress.revision + 1, mode: .finish)
            leaveEditor(afterSaving: stored)
            display(stored)
        }
        // The authenticated reader can now take over this finished visit.
        if store.writing != nil { await store.retireWriting() }
    }

    // The store has already closed the old ticket. A layout change can require
    // another decode, never another save. The mounted rows can retry a failed load.
    private func presentCommitted(_ entry: JournalEntry, from ticket: EditSession, access: UUID,
                                  prepared: PreparedPage?, next: EditSession? = nil) async throws {
        func current() -> Bool {
            session?.id == ticket.id && !Task.isCancelled && store.media.session.openID == access
        }
        if session?.id == ticket.id {
            progress.preparingExit = false
            progress.saved = progress.revision
        }
        let target = next?.entry ?? entry
        var images = prepared?.images
        if current(), prepared?.fits(viewport(for: target.day, late: false), scale: displayScale) != true {
            images?.clear()
            let updated = try? await preheatFirstScreen(target, editing: next != nil, recorded: target.passages)
            images = updated?.images
        }
        guard current() else {
            defer {
                if session?.id == ticket.id {
                    leaveEditor()
                    display(nil)
                }
            }
            if let next, session?.id != next.id { try await store.abandonOpening(next) }
            throw CancellationError()
        }
        leaveEditor(afterSaving: entry, continuing: next != nil)
        firstScreen = images
        if let next { enterEditor(next) }
        else {
            entryCache[entry.day] = entry
            display(entry)
        }
    }

    func finish(sealing: Bool = false) async throws {
        guard let ticket = session else { return }
        guard let access = store.media.session.openID else { throw CancellationError() }
        autosave?.cancel()
        progress.preparingExit = true
        defer { if session?.id == ticket.id { progress.preparingExit = false } }
        let (entry, prepared) = try await progress.finish(passages, in: ticket, store: store, sealing: sealing) {
            try await preheatFirstScreen($0, recorded: $1)
        }
        try await presentCommitted(entry, from: ticket, access: access, prepared: prepared)
        if sealing {
            sealCount += 1
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        let index = try await store.skyIndex()
        guard !Task.isCancelled, access == store.media.session.openID, !writing else { return }
        (days, cloudHours) = index
        if let focus, !days.contains(focus) { self.focus = days.first }
        window = WritingWindow()
        scheduleNeighborPreload(around: entry.day)
    }

    func switchTo(_ target: Day) async throws {
        guard let current = session, target != current.day else { return }
        progress.preparingExit = true
        defer { if session?.id == current.id { progress.preparingExit = false } }
        guard let access = store.media.session.openID else { throw CancellationError() }
        let destination = try await store.entry(target) ?? JournalEntry(day: target)
        guard access == store.media.session.openID, session?.id == current.id else { throw CancellationError() }
        guard destination.editable(in: WritingWindow()) else { throw JournalFailure.sealed }
        let prepared = try await preheatFirstScreen(destination, editing: true, recorded: destination.passages)
        autosave?.cancel()
        let change = try await store.changeDay(to: destination, from: current, parts: passages,
                                               revision: progress.revision + 1, access: access)
        #if DEBUG
        DraftProgress.didCommit?()
        #endif
        try await presentCommitted(change.previous, from: current, access: access, prepared: prepared, next: change.next)
        try await checkOtherDay()
        let index = try await store.skyIndex()
        guard !Task.isCancelled, access == store.media.session.openID, session?.id == change.next.id else { return }
        (days, cloudHours) = index
        if let focus, !days.contains(focus) { self.focus = days.first }
    }

    func move(_ id: UUID) async throws {
        guard let ticket = session else { return }
        autosave?.cancel()
        progress.revision += 1
        let draft = try await store.save(passages, in: ticket, revision: progress.revision, mode: .draft)
        windows?.changed(by: self, entry: draft)
        session?.entry = draft
        page = draft
        progress.saved = progress.revision
        confirmRecordings(through: progress.saved)
        entryCache.removeAll()
        let result = try await store.move(id, in: ticket)
        windows?.changed(by: self)
        session?.entry = result
        page = result
        passages = result.passages.map(\.groupingPhotos) + [Passage()]
        (days, cloudHours) = try await store.skyIndex()
        if let day = reference?.day, day == window.other(than: ticket.day) {
            let moved = try await store.entry(day)
            if reference?.day == day { updateReference(moved) }
        }
    }

    func remove() async throws {
        guard let ticket = session else { return }
        autosave?.cancel()
        try await store.remove(ticket)
        leaveEditor()
        display(nil)
        try await refresh()
    }

    private func leaveEditor(afterSaving entry: JournalEntry? = nil, continuing: Bool = false) {
        if !continuing {
            bodyCursor = nil
            captionCursor = nil
            windows?.release(self)
        }
        windows?.changed(by: self, entry: entry)
        confirmRecordings(through: progress.revision)
        if let entry, let message = entry.retainedDraftNotice(for: passages) { notice = message }
        session = nil
        stamp = PassageStamp()
        places.forget()
        otherAvailable = false
    }

    // A scene can disappear while a rejected save is awaiting the user's
    // decision. Move that same rejected ticket, never start a fresh edit.
    func recoverConflict(from old: Notebook) -> Bool {
        guard store === old.store, let ticket = old.session, !writing else { return false }
        cancelRead()
        stopPreloading()
        firstScreen = nil
        old.session = nil
        enterEditor(ticket)
        passages = old.passages
        progress = old.progress
        recordingReceipts = old.recordingReceipts
        old.recordingReceipts.removeAll()
        reportConflict()
        return true
    }

    func reportConflict() {
        guard let ticket = session else { return }
        notice = "这一天在别处有了改动。取消后可复制当前内容。放弃未存修改后，将重新读取已保存的版本。"
        noticeAction = NoticeAction(title: "放弃未存修改") { book in
            guard book.session?.id == ticket.id, !book.store.media.session.locked else { return }
            book.perform {
                book.autosave?.cancel()
                await book.savingDraft?.value
                try await book.store.discardConflictedEdit(ticket)
                book.leaveEditor()
                book.display(nil)
                if let message = try await book.store.receiveWriting() { book.notice = message }
                try await book.refresh()
                if book.days.contains(ticket.day) { try await book.read(ticket.day) }
            }
        }
    }

    func endEditing() {
        settleComposition()
        if SkyPlatform.largeScreen { windows?.endEditing(in: self) }
        else { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
    }

    func perform(_ operation: @MainActor @escaping () async throws -> Void) {
        guard !busy, pendingRecording == nil else { return }
        if writing { endEditing() }
        busy = true
        let wasWriting = writing
        Task {
            do { try await operation() }
            catch is CancellationError { }
            catch is EditConflict {
                reportConflict()
                busy = false
                return
            }
            catch JournalFailure.moveConflict(let day) {
                let ticket = session?.id
                let access = store.media.session.openID
                notice = JournalFailure.moveConflict(day).localizedDescription
                noticeAction = NoticeAction(title: "查看另一版") { book in
                    guard let ticket, book.session?.id == ticket,
                          let access, book.store.media.session.openID == access else { return }
                    book.perform { try await book.switchTo(day) }
                }
            }
            catch { notice = error.localizedDescription }
            busy = false
            if wasWriting {
                if writing { await flush() }
                else { await syncFolder() }
            } else if watchesSharedFolder, sync.needsCheck {
                await syncFolder()
            }
        }
    }

    func watchFolder(_ link: FolderLink) async {
        do {
            try await FolderAccess.observe(link, observer: sync.observer) { [weak self] in
                await self?.folderChanged(link)
            }
        } catch {
            if !Task.isCancelled, sync.link == link { await syncFolder() }
        }
    }

    private func folderChanged(_ link: FolderLink) {
        guard link == sync.link, sync.active, !sync.limited else { return }
        Task { await syncFolder() }
    }

    func syncFolder(manual: Bool = false, cleanup: FolderCleanup? = nil) async {
        guard store.writing == nil, !writing, !busy else { return }
        await sync.update(manual: manual, cleanup: cleanup) { [weak self] in
            guard let self, self.sync.active, !self.writing else { return }
            do { try await self.refresh(afterLibraryChange: true) }
            catch is CancellationError {}
            catch { self.notice = error.localizedDescription }
        }
    }
}
