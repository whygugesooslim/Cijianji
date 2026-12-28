import Foundation

// A second selection of the same day is still a different request. A lock
// and immediate unlock also invalidate any pending page or retry action.
struct ReadingRequest {
    let id: UUID
    let access: UUID
    let revision: Int

    func isSelected(_ selection: UUID, in store: JournalStore) -> Bool {
        !Task.isCancelled && id == selection && access == store.media.session.openID
    }

    func isCurrent(_ selection: UUID, in store: JournalStore, revision current: Int) -> Bool {
        revision == current && isSelected(selection, in: store)
    }
}
