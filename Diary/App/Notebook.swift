import Observation
import UIKit

@MainActor @Observable
final class Notebook {
    let store: JournalStore
    let places = Places()
    let sync: CloudSync
    private(set) var days = [Day]()
    private(set) var cloudHours: [Day: Int]?
    private(set) var focus: Day?
    private(set) var page: JournalEntry?
    private(set) var session: EditSession?
    private(set) var passages = [Passage]()
    private(set) var busy = false
    private(set) var window = WritingWindow()
    private(set) var otherAvailable = false
    private(set) var sealCount = 0
    var showingLate = false
    var notice: String?
    private let locate: Bool
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var saved = 0
    @ObservationIgnored private var autosave: Task<Void, Never>?
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var protection = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var manuallySet = Set<UUID>()
    @ObservationIgnored private var firstMark: (id: UUID, time: Date, offset: Int, city: String?)?

    init(store: JournalStore, locate: Bool = true) {
        self.store = store
        self.locate = locate
        sync = CloudSync(store: store)
    }

    var writing: Bool { session != nil }
    var visible: [Passage] { showingLate ? page?.late.map(\.groupingPhotos) ?? [] : passages }
    var editable: Bool { page?.editable(in: window) == true }
    var hasContent: Bool { passages.contains { !$0.isEmpty } }

    func load() async throws {
        try await store.pruneMedia()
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
        window = WritingWindow()
        try await store.settle()
        (days, cloudHours) = try await store.skyIndex()
        if let day = page?.day, !writing {
            let fresh = try await store.entry(day)
            guard page?.day == day, !writing else { return }
            display(fresh)
        }
        if let focus, !days.contains(focus) { self.focus = days.first }
        try await checkOtherDay()
    }

    private func checkOtherDay() async throws {
        otherAvailable = false
        guard let day = session?.day, window.includes(day) else { return }
        let other = try await store.entry(window.other(than: day))
        if session?.day == day { otherAvailable = other?.sealedAt == nil }
    }

    private func display(_ entry: JournalEntry?) {
        if let entry, !entry.isEmpty {
            if page?.day != entry.day || entry.late.isEmpty { showingLate = false }
            page = entry
            focus = entry.day
            passages = entry.passages.map(\.groupingPhotos)
        } else {
            page = nil
            passages = []
            showingLate = false
        }
    }

    func read(_ day: Day, late: Bool = false) async throws {
        guard !writing else { throw JournalFailure.busy }
        let entry = try await store.entry(day)
        guard !writing else { return }
        display(entry)
        showingLate = (late && page?.late.isEmpty == false) || (page?.passages.isEmpty == true)
    }

    func close() {
        guard !writing else { return }
        display(nil)
    }

    func step(older: Bool) async throws {
        guard let day = page?.day, let i = days.firstIndex(of: day) else { return }
        let next = i + (older ? 1 : -1)
        if days.indices.contains(next) { try await read(days[next]) }
    }

    func start(_ day: Day? = nil) async throws {
        let ticket = try await store.begin(day)
        session = ticket
        page = ticket.entry
        window = WritingWindow()
        showingLate = false
        revision = 0
        saved = 0
        passages = ticket.entry.passages.map(\.groupingPhotos) + [Passage()]
        try await checkOtherDay()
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
            if next[i].beganAt != nil { next[i].modifiedAt = now }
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

    func preserveDraft() {
        guard writing, !busy, saved < revision else { return }
        autosave?.cancel()
        guard protection == .invalid else { return }
        protection = UIApplication.shared.beginBackgroundTask(withName: "保存落笔") { [weak self] in
            self?.endProtection()
        }
        Task { await flush() }
    }

    private func endProtection() {
        guard protection != .invalid else { return }
        UIApplication.shared.endBackgroundTask(protection)
        protection = .invalid
    }

    func flush() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false; endProtection() }
        while let ticket = session, saved < revision, !busy {
            let number = revision
            do {
                _ = try await store.save(passages, in: ticket, revision: number, mode: .draft)
                guard session?.id == ticket.id else { return }
                saved = max(saved, number)
            } catch {
                guard session?.id == ticket.id, !busy else { return }
                if number != revision { continue }
                notice = error.localizedDescription
                return
            }
        }
    }

    func finish(sealing: Bool = false) async throws {
        guard let ticket = session else { return }
        autosave?.cancel()
        let entry = try await store.save(passages, in: ticket, revision: revision + 1, mode: sealing ? .seal : .finish)
        if !hasContent && !entry.isEmpty {
            notice = "已过可删除的日期，保留并封存了最后一次保存的内容。"
        }
        leaveEditor()
        display(entry)
        if sealing {
            sealCount += 1
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        (days, cloudHours) = try await store.skyIndex()
        if let focus, !days.contains(focus) { self.focus = days.first }
        window = WritingWindow()
    }

    func switchTo(_ target: Day) async throws {
        guard let current = session?.day, target != current else { return }
        try await finish()
        try await start(target)
    }

    func move(_ id: UUID) async throws {
        guard let ticket = session else { return }
        autosave?.cancel()
        revision += 1
        _ = try await store.save(passages, in: ticket, revision: revision, mode: .draft)
        saved = revision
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

    private func leaveEditor() {
        session = nil
        firstMark = nil
        places.forget()
        manuallySet.removeAll()
        otherAvailable = false
    }

    func perform(_ operation: @MainActor @escaping () async throws -> Void) {
        guard !busy else { return }
        if writing {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        busy = true
        let wasWriting = writing
        Task {
            do { try await operation() }
            catch { notice = error.localizedDescription }
            busy = false
            if wasWriting {
                if writing { await flush() }
                else { await updateCloud() }
            }
        }
    }

    func updateCloud() async {
        guard !writing, !busy else { return }
        if await sync.update(), !writing, !busy {
            do { try await refresh() } catch { notice = error.localizedDescription }
        }
    }
}
