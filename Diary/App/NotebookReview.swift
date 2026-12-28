import DiaryDomain
import Foundation

extension PrivacyLock.Review {
    func destination(in days: [Day]) -> (day: Day, passage: UUID?)? {
        guard let first = days.first else { return nil }
        switch self {
        case .overview, .settings, .search: return nil
        case .random: return (days.dropFirst().randomElement() ?? first, nil)
        case .latest: return (first, nil)
        case .entry(let day, let passage): return days.contains(day) ? (day, passage) : (first, nil)
        }
    }
}

extension Notebook: LockPresentation {
    func concealForLock() {
        pausePredictions(true)
        firstScreen?.clear()
    }

    // Restore the existing page without closing or scrolling it. The ordinary
    // home refresh runs after disclosure, which would be one frame too late.
    func restoreSkyHistory() async {
        guard store.writing == nil, let access = store.media.session.openID, skyHistory.access != access else { return }
        let generation = libraryRevision
        // A failed preferences migration is retried on the next refresh.
        // It must never prevent the journal itself from opening.
        guard let saved = try? await store.skyHistory(today: Day(.now)),
              generation == libraryRevision, skyHistory.access != access else { return }
        skyHistory.restore(saved, from: store, access: access)
    }

    func prepareReview(_ target: PrivacyLock.Review, validate: () throws -> Void) async throws -> Bool {
        try await commitBeforeReview()
        try validate()
        // Discard a previous private page before opening a different one,
        // including a new passage written on an already sealed day.
        if page != nil { close() }
        if let message = try await store.receiveWriting() { notice = message }
        try validate()
        try await refresh()
        try validate()
        guard let item = target.destination(in: days) else { return false }
        do { try await read(item.day, containing: item.passage) }
        catch {
            try validate()
            if notice == nil { notice = error.localizedDescription }
        }
        return true
    }
}
