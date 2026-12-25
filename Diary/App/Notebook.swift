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
    let skyHistory = SkyHistory()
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
    private(set) var firstScreen: FirstScreenImages?
    private(set) var session: EditSession?
    private(set) var passages = [Passage]()
    private(set) var busy = false
    private(set) var returning = false
    @ObservationIgnored var skyOrigin: SkyBookmark?
    @ObservationIgnored private var visibleDays = [Day]()
    @ObservationIgnored private var readRequest = UUID()
    @ObservationIgnored private weak var activeTurn: ReaderTurn?
    private(set) var libraryRevision = 0
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var predictionsPaused = false
    private(set) var window = WritingWindow() {
        didSet { if oldValue.today != window.today { updatePastYears() } }
    }
    private(set) var otherAvailable = false
    private(set) var sealCount = 0
    var showingLate = false
    var notice: String?
    var allowsLocation: Bool { locate }
    private let locate: Bool
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var saved = 0
    @ObservationIgnored private var autosave: Task<Void, Never>?
    @ObservationIgnored private var savingDraft: Task<Void, Never>?
    @ObservationIgnored private var pendingRecording: Recording?
    @ObservationIgnored private var recordingReceipts: [Int: URL] = [:]
    @ObservationIgnored private var savingRecording: Task<UUID, Error>?
    @ObservationIgnored private var preparingExit = false
    @ObservationIgnored private var protection = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var manuallySet = Set<UUID>()
    @ObservationIgnored private var firstMark: (id: UUID, time: Date, offset: Int, city: String?)?
    @ObservationIgnored private(set) var viewport = CGSize(width: 393, height: 852)
    @ObservationIgnored private(set) var displayScale: CGFloat = 3
    @ObservationIgnored private(set) var entryCache: [Day: JournalEntry] = [:]
    @ObservationIgnored private(set) var readingLayouts: [Day: DiaryComposer.ReadingLayout] = [:]
    @ObservationIgnored private var cacheAccess: UUID?
    @ObservationIgnored private var homeTask: Task<Void, Never>?
    @ObservationIgnored private var neighborTask: Task<Void, Never>?

    init(store: JournalStore, locate: Bool = true) {
        self.store = store
        self.locate = locate
        sync = FolderSync(store: store)
    }

    var writing: Bool { session != nil }
    var visible: [Passage] { showingLate ? page?.late.map(\.groupingPhotos) ?? [] : passages }
    var editable: Bool { page?.editable(in: window) == true }
    var hasContent: Bool { passages.contains { !$0.isEmpty } }

    private func updatePastYears() {
        pastYears = store.writing == nil ? window.today.pastYears(in: days) : []
    }

    // A reader left open over midnight keeps its original month and day.
    var readingDays: [Day] {
        guard let revisit else { return days }
        return revisit.today == window.today ? pastYears : revisit.today.pastYears(in: days)
    }

    func neighbor(of day: Day, older: Bool) -> Day? {
        let order = readingDays
        guard let i = order.firstIndex(of: day) else { return nil }
        let next = i + (older ? 1 : -1)
        return order.indices.contains(next) ? order[next] : nil
    }

    func updateViewport(size: CGSize, scale: CGFloat) {
        let previous = (viewport, displayScale)
        if size.width > 0 && size.height > 0 { viewport = size }
        if scale > 0 { displayScale = scale }
        if previous != (viewport, displayScale), let page, !writing, !returning {
            activeTurn?.reset()
            readingLayouts.removeAll()
            scheduleNeighborPreload(around: page.day)
        }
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

    func refresh() async throws {
        // Drop the old paper before the first suspension, including an
        // already released swipe or a year queued behind its return glide.
        activeTurn?.reset()
        stopPreloading()
        entryCache.removeAll()
        libraryRevision &+= 1
        let generation = libraryRevision
        guard let access = store.media.session.openID else { throw CancellationError() }
        cacheAccess = access
        func current() -> Bool { generation == libraryRevision && access == store.media.session.openID }
        window = WritingWindow()
        try await store.settle()
        let index = try await store.skyIndex()
        guard current() else { return }
        await restoreSkyHistory()
        guard current() else { return }
        (days, cloudHours) = index
        if let day = page?.day, !writing {
            // A sync can leave a tombstone or remove the row entirely.
            let fresh = try await store.entry(day).flatMap { $0.isEmpty ? nil : $0 }
            guard current(), page?.day == day, !writing else { return }
            entryCache[day] = fresh
            if let fresh, fresh != page {
                let late = fresh.passages.isEmpty || (showingLate && !fresh.late.isEmpty)
                let prepared = try await preheatFirstScreen(fresh, late: late)
                guard current(), page?.day == day, !writing else { return }
                // A same-day selection may already have mounted the fresh
                // entry with its own original/late sheet and bitmaps.
                if fresh != page {
                    firstScreen = prepared
                    display(fresh)
                }
            } else if fresh == nil {
                activeTurn?.reset()
                display(nil)
            }
            if page != nil { scheduleNeighborPreload(around: day) }
        }
        if let focus, !days.contains(focus) { self.focus = days.first }
        try await checkOtherDay()
        if page == nil && !writing { scheduleHomePreload() }
    }

    private func checkOtherDay() async throws {
        otherAvailable = false
        guard store.writing == nil, let day = session?.day, window.includes(day) else { return }
        let other = try await store.entry(window.other(than: day))
        if session?.day == day { otherAvailable = other?.sealedAt == nil }
    }

    private func display(_ entry: JournalEntry?, grouped: [Passage]? = nil) {
        if let entry, !entry.isEmpty {
            showingLate = entry.passages.isEmpty || (showingLate && page?.day == entry.day && !entry.late.isEmpty)
            page = entry
            if revisit == nil { focus = entry.day }
            passages = grouped ?? entry.passages.map(\.groupingPhotos)
        } else {
            revisit = nil
            firstScreen = nil
            page = nil
            passages = []
            showingLate = false
        }
    }

    // Reading is reversible. Keep the previous page interactive while a
    // missing target is prepared, without borrowing the editor's busy flag.
    func requestRead(_ day: Day, late: Bool = false, containing passage: UUID? = nil, origin: SkyBookmark? = nil,
                     revisit: Revisit? = nil,
                     completion: @escaping @MainActor () -> Void = {}) {
        cancelRead()
        let access = store.media.session.openID
        opening = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                guard let access, access == store.media.session.openID else { throw CancellationError() }
                try await open(day, late: late, containing: passage, revisit: revisit)
                if let origin { skyOrigin = origin }
            } catch is CancellationError { }
            catch { if !Task.isCancelled { notice = error.localizedDescription } }
            if !Task.isCancelled {
                opening = nil
                completion()
            }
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
        readRequest = UUID()
    }

    func read(_ day: Day, late: Bool = false, containing passage: UUID? = nil, revisit: Revisit? = nil) async throws {
        try Task.checkCancellation()
        cancelRead()
        try await open(day, late: late, containing: passage, revisit: revisit)
    }

    private func open(_ day: Day, late: Bool, containing passage: UUID?, revisit: Revisit?) async throws {
        guard !writing else { throw JournalFailure.busy }
        if let revisit {
            let continuing = self.revisit?.today == revisit.today
            guard store.writing == nil, (continuing ? readingDays : pastYears).contains(day),
                  continuing || revisit.today == window.today else { throw CancellationError() }
        }
        homeTask?.cancel()
        returning = false
        if page == nil { skyOrigin = nil }
        let prepared = try await prepareReading(day, late: late, containing: passage)
        if let revisit, self.revisit?.today != revisit.today, revisit.today != Day(.now) {
            throw CancellationError()
        }
        try present(prepared, revisit: revisit)
    }

    /// Dragging can prepare a second, read-only paper without changing the current day.
    struct Reading {
        let entry: JournalEntry
        let late: Bool
        let layout: DiaryComposer.ReadingLayout
        let images: FirstScreenImages?
        fileprivate let request: UUID
        fileprivate let access: UUID
        fileprivate let generation: Int
    }

    private func layout(for entry: JournalEntry, late: Bool) -> DiaryComposer.ReadingLayout {
        let source = late ? entry.late : entry.passages
        if let cached = readingLayouts[entry.day], cached.fits(viewport, scale: displayScale),
           cached.source == source { return cached }
        return DiaryComposer.ReadingLayout(source, viewport: viewport, scale: displayScale)
    }

    func prepareReading(_ day: Day, late: Bool = false, containing passage: UUID? = nil) async throws -> Reading {
        try Task.checkCancellation()
        readRequest = UUID()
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
            let generation = libraryRevision
            let target: JournalEntry?
            if let cached = entryCache[day] { target = cached }
            else { target = try await store.entryForReading(day) }
            try checkRequest()
            guard generation == libraryRevision else { continue }
            guard let entry = target, !entry.isEmpty else { throw JournalFailure.invalid }
            let useLate = (late && !entry.late.isEmpty) || entry.passages.isEmpty
                || (passage != nil && entry.late.contains { $0.id == passage })
            let layout = layout(for: entry, late: useLate)
            let prepared = try await FirstScreenImages.prepare(layout.targets, in: store.media, priority: 3,
                                                               pin: activeTurn == nil)
            try checkRequest()
            guard generation == libraryRevision else { continue }
            guard layout.fits(viewport, scale: displayScale) else {
                prepared?.clear()
                await JournalFace.prepare([.current])
                continue
            }
            return Reading(entry: entry, late: useLate, layout: layout,
                           images: prepared, request: request, access: access, generation: generation)
        }
    }

    func completeTurn(_ reading: Reading, from origin: Day) throws {
        guard page?.day == origin, !busy, readingDays.contains(reading.entry.day) else { throw CancellationError() }
        try present(reading, revisit: revisit)
    }

    func accepts(_ reading: Reading) -> Bool {
        !writing && !returning && reading.request == readRequest && reading.generation == libraryRevision &&
            reading.access == store.media.session.openID && reading.layout.fits(viewport, scale: displayScale)
    }

    private func present(_ reading: Reading, revisit: Revisit?) throws {
        try Task.checkCancellation()
        guard accepts(reading) else { throw CancellationError() }
        readRequest = UUID()
        let entry = reading.entry
        if activeTurn != nil { DiaryImages.trim(keeping: Set(reading.layout.targets.map(\.file.id))) }
        firstScreen = reading.images
        entryCache[entry.day] = entry
        readingLayouts[entry.day] = reading.layout
        self.revisit = revisit
        if let revisit { skyHistory.visit(revisit.today) }
        if let bookmark = revisit?.bookmark {
            skyOrigin = bookmark
            focus = bookmark.day
        }
        display(entry, grouped: reading.late ? nil : reading.layout.grouped)
        showingLate = reading.late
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
            if store.media.session.locked { skyHistory.clear(); cancelRead() }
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
        DiaryImages.trim(keeping: [], aggressive: true)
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
                let layout = self.layout(for: entry, late: entry.passages.isEmpty)
                self.readingLayouts[target] = layout
                _ = try? await FirstScreenImages.prepare(layout.targets, in: self.store.media, priority: 1)
            }
        }
    }

    private func preheatFirstScreen(_ entry: JournalEntry, late: Bool = false,
                                    editing: Bool = false) async throws -> FirstScreenImages? {
        let grouped = (late ? entry.late : entry.passages).map(\.groupingPhotos)
        guard let access = store.media.session.openID else { throw CancellationError() }
        // The editor enters at the last paragraph, reading starts at the top.
        // Let the scrolling view handle the half-screen margin once mounted.
        while true {
            try Task.checkCancellation()
            let layout = (viewport, displayScale, JournalFace.current)
            let height = max(1, viewport.height)
            let targets = DiaryComposer.mediaTargets(in: grouped, width: viewport.width,
                                                     viewportHeight: height, scale: displayScale, editing: editing,
                                                     yRange: editing ? nil : 0...height)
            let images = try await FirstScreenImages.prepare(targets, in: store.media, priority: 3)
            try Task.checkCancellation()
            guard access == store.media.session.openID else { throw CancellationError() }
            if layout == (viewport, displayScale, JournalFace.current) { return images }
            images?.clear()
            await JournalFace.prepare([.current])
        }
    }

    func step(older: Bool) async throws {
        guard let day = page?.day, let next = neighbor(of: day, older: older) else { return }
        try await read(next, revisit: revisit)
    }

    func start(_ day: Day? = nil) async throws {
        sync.interrupt()
        cancelRead()
        stopPreloading()
        if page == nil { skyOrigin = nil }
        returning = false
        await JournalFace.prepare([.current])
        let ticket = try await store.begin(day)
        do {
            firstScreen = try await preheatFirstScreen(ticket.entry, editing: true)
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
        revisit = nil
        entryCache.removeAll()
        session = ticket
        page = ticket.entry
        window = WritingWindow()
        showingLate = false
        revision = 0
        saved = 0
        passages = ticket.entry.passages.map(\.groupingPhotos) + [Passage()]
    }

    // Recording, drawing and importing may finish somewhere else. Keep only
    // a provisional stamp until actual content is accepted into this passage.
    func markStart(_ id: UUID, at time: Date, zone: TimeZone = .current) {
        guard let ticket = session?.id, let part = passages.first(where: { $0.id == id }),
              part.beganAt == nil, firstMark?.time != time || firstMark?.id != id else { return }
        firstMark = (id, time, zone.secondsFromGMT(for: time), nil)
        guard locate, UIApplication.shared.applicationState != .background else { return }
        places.capture(for: id) { [weak self] city in
            guard let self, session?.id == ticket, !manuallySet.contains(id) else { return }
            if firstMark?.id == id && firstMark?.time == time {
                firstMark?.city = city
            } else if let index = passages.firstIndex(where: { $0.id == id && $0.beganAt == time }),
                      passages[index].city == nil {
                var result = passages
                result[index].city = city
                replace(result)
            }
        }
    }

    func discardMark() {
        guard firstMark != nil else { return }
        firstMark = nil
        places.forget()
    }

    func replace(_ new: [Passage]) {
        guard session != nil, !busy, new != passages else { return }
        let now = Date()
        var next = new
        for i in next.indices {
            let id = next[i].id
            let old = passages.first { $0.id == id }
            guard next[i] != old else { continue }
            if let old, let date = old.beganAt {
                next[i].beganAt = date
                next[i].offsetSeconds = old.offsetSeconds
                next[i].dateOnly = old.dateOnly
            } else if !next[i].isEmpty {
                let start = next[i].beganAt ?? now
                markStart(id, at: start)
                next[i].beganAt = start
                if let mark = firstMark, mark.id == id, mark.time == start {
                    next[i].offsetSeconds = mark.offset
                    next[i].city = next[i].city ?? mark.city
                    firstMark = nil
                } else {
                    next[i].offsetSeconds = TimeZone.current.secondsFromGMT(for: start)
                }
            }
            if next[i].beganAt != nil { next[i].modifiedAt = now.advanced(past: old?.revision) }
        }
        passages = next
        revision += 1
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
        manuallySet.insert(id)
        func value(_ text: String) -> String? {
            let words = text.split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return words.isEmpty ? nil : words
        }
        var next = passages
        next[i].city = value(city)
        next[i].place = next[i].city == nil ? nil : value(place)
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
            recordingReceipts[revision] = clip.source.folder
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
        if clip.published { try? FileManager.default.removeItem(at: store.media.url(for: clip.file)) }
        clip.source.discard()
        if pendingRecording === clip { pendingRecording = nil }
    }

    private func confirmRecordings(through number: Int) {
        for (revision, folder) in recordingReceipts where revision <= number {
            try? FileManager.default.removeItem(at: folder)
            recordingReceipts[revision] = nil
        }
    }

    // The editor stops accepting changes while the next screen is prepared.
    // Its ticket can still persist the latest revision if we leave the app.
    private var canSaveDraft: Bool { !busy || preparingExit }

    func preserveDraft() {
        guard writing, canSaveDraft, saved < revision || savingRecording != nil else { return }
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
        while let ticket = session, canSaveDraft {
            if let savingRecording {
                _ = await savingRecording.result
                continue
            }
            guard saved < revision, !store.media.session.locked else { return }
            let number = revision
            do {
                _ = try await store.save(passages, in: ticket, revision: number, mode: .draft)
                guard session?.id == ticket.id else { return }
                saved = max(saved, number)
                confirmRecordings(through: saved)
            } catch {
                guard session?.id == ticket.id, !busy else { return }
                if number != revision { continue }
                notice = error.localizedDescription
                return
            }
        }
    }

    // Commit under the cover before switching libraries. A failed final write
    // must leave the live editor in place, even when its autosave was pending.
    func commitBeforeReview() async throws {
        if let clip = pendingRecording { _ = try await saveRecording(clip).value }
        await savingDraft?.value
        guard !busy, !store.media.hasActiveWrites else { throw JournalFailure.busy }
        cancelRead()
        guard let ticket = session else { return }
        autosave?.cancel()
        let stored = try await store.save(passages, in: ticket, revision: revision + 1, mode: .finish)
        leaveEditor(afterSaving: stored)
        display(stored)
    }

    func finish(sealing: Bool = false) async throws {
        guard let ticket = session else { return }
        autosave?.cancel()
        preparingExit = true
        defer { preparingExit = false }
        // A failed image read must leave the current editor and its live
        // session together. Finish only when the reading layout is usable.
        let now = Date(), zone = TimeZone.current
        var preview = JournalEntry(day: ticket.day, passages: passages.filter { !$0.isEmpty })
        if preview.isEmpty, !sealing, let draft = try await store.retainedDraftIfExpired(ticket, at: now, zone: zone) {
            preview = draft
        }
        let prepared = try await preheatFirstScreen(preview)
        let entry = try await store.save(passages, in: ticket, revision: revision + 1, mode: sealing ? .seal : .finish,
                                         at: now, zone: zone)
        entryCache[entry.day] = entry
        firstScreen = prepared
        leaveEditor(afterSaving: entry)
        display(entry)
        if sealing {
            sealCount += 1
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        (days, cloudHours) = try await store.skyIndex()
        if let focus, !days.contains(focus) { self.focus = days.first }
        window = WritingWindow()
        scheduleNeighborPreload(around: entry.day)
    }

    func switchTo(_ target: Day) async throws {
        guard let current = session, target != current.day else { return }
        preparingExit = true
        defer { preparingExit = false }
        let destination = try await store.entry(target) ?? JournalEntry(day: target)
        guard destination.editable(in: WritingWindow()) else { throw JournalFailure.sealed }
        let prepared = try await preheatFirstScreen(destination, editing: true)
        autosave?.cancel()
        let change = try await store.changeDay(to: destination, from: current, parts: passages, revision: revision + 1)
        leaveEditor(afterSaving: change.previous)
        firstScreen = prepared
        enterEditor(change.next)
        try await checkOtherDay()
        (days, cloudHours) = try await store.skyIndex()
        if let focus, !days.contains(focus) { self.focus = days.first }
    }

    func move(_ id: UUID) async throws {
        guard let ticket = session else { return }
        autosave?.cancel()
        revision += 1
        _ = try await store.save(passages, in: ticket, revision: revision, mode: .draft)
        saved = revision
        confirmRecordings(through: saved)
        entryCache.removeAll()
        let result = try await store.move(id, in: ticket)
        page = result
        passages = result.passages.map(\.groupingPhotos) + [Passage()]
        (days, cloudHours) = try await store.skyIndex()
    }

    func remove() async throws {
        guard let ticket = session else { return }
        autosave?.cancel()
        try await store.remove(ticket)
        leaveEditor()
        display(nil)
        try await refresh()
    }

    private func leaveEditor(afterSaving entry: JournalEntry? = nil) {
        confirmRecordings(through: revision)
        if let entry, !hasContent && !entry.isEmpty {
            notice = "已过可删除的日期，保留并封存了最后一次保存的内容。"
        }
        session = nil
        firstMark = nil
        places.forget()
        manuallySet.removeAll()
        otherAvailable = false
    }

    func perform(_ operation: @MainActor @escaping () async throws -> Void) {
        guard !busy, pendingRecording == nil else { return }
        if writing {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        busy = true
        let wasWriting = writing
        Task {
            do { try await operation() }
            catch is CancellationError { }
            catch { notice = error.localizedDescription }
            busy = false
            if wasWriting {
                if writing { await flush() }
                else { await syncFolder() }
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
            do { try await self.refresh() }
            catch is CancellationError {}
            catch { self.notice = error.localizedDescription }
        }
    }
}
