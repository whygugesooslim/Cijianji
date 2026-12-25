import Foundation
import Observation

// Only the unlocked notebook owns these marks. A locked writing visit, a
// theme preview and a different library must never inherit the same lights.
@MainActor @Observable
final class SkyHistory {
    @ObservationIgnored private(set) var lights = Set<Day>()
    private(set) var visited: Day?
    @ObservationIgnored private weak var store: JournalStore?
    @ObservationIgnored private(set) var access: UUID?

    func restore(_ saved: (Set<Day>, Day?), from store: JournalStore, access: UUID) {
        guard store.media.session.openID == access, store.writing == nil else { return }
        self.store = store
        self.access = access
        (lights, visited) = saved
    }

    func clear() {
        lights = []
        visited = nil
        store = nil
        access = nil
    }

    func keep(_ days: [Day]) {
        guard let store, let access, store.media.session.openID == access else { return }
        let added = days.filter { lights.insert($0).inserted }
        guard !added.isEmpty else { return }
        Task { try? await store.remember(lights: added, access: access) }
    }

    func visit(_ day: Day) {
        guard day != visited, let store, let access, store.media.session.openID == access else { return }
        visited = day
        Task { try? await store.remember(visit: day, access: access) }
    }

    func retain(in days: [Day], pastYears: [Day], today: Day) {
        if !lights.isEmpty { lights.formIntersection(days) }
        if visited != today || pastYears.isEmpty { visited = nil }
    }
}
