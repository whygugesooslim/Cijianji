import DiaryDomain
import Foundation
import SwiftUI

extension EnvironmentValues {
    @Entry var writingImageFailures: EditSession.ImageFailures?
}

@MainActor protocol WritingPreview {
    var unavailable: Set<UUID> { get }
}

extension JournalEntry {
    func retainedDraftNotice(for input: [Passage]) -> String? {
        guard !isEmpty, input.allSatisfy(\.isEmpty) else { return nil }
        return "已过可删除的日期，保留并封存了最后一次保存的内容。"
    }
}

// A window may stop accepting input while the next page is prepared. Its
// current draft still belongs to the original ticket until the store commits.
struct DraftProgress {
    #if DEBUG
    @TaskLocal static var didCommit: (@MainActor @Sendable () -> Void)?
    #endif
    var revision = 0
    var saved = 0
    var preparingExit = false

    func needsSave(busy: Bool, recording: Bool = false) -> Bool {
        (!busy || preparingExit) && (revision > saved || recording)
    }

    @MainActor
    func finish<Preview: WritingPreview>(_ parts: [Passage], in ticket: EditSession, store: JournalStore,
                                        sealing: Bool,
                                        prepare: (JournalEntry, [Passage]) async throws -> Preview?) async throws
        -> (JournalEntry, Preview?) {
        guard let access = store.media.session.openID else { throw CancellationError() }
        let now = Date(), zone = TimeZone.current
        var preview = JournalEntry(day: ticket.day, passages: parts.filter { !$0.isEmpty })
        if preview.isEmpty, !sealing, let draft = try await store.retainedDraftIfExpired(ticket, at: now, zone: zone) {
            preview = draft
        }
        // Only the live ticket includes references accepted by a recent autosave.
        guard let current = await store.session, current.id == ticket.id else { throw JournalFailure.expired }
        let images = try await prepare(preview, sealing ? preview.passages : current.entry.passages)
        guard !Task.isCancelled, store.media.session.openID == access else { throw CancellationError() }
        if sealing, let images, !images.unavailable.isEmpty {
            images.unavailable.forEach(ticket.imageFailures.record)
            throw MediaVault.IncompleteSeal()
        }
        let entry = try await store.save(parts, in: ticket, revision: revision + 1, mode: sealing ? .seal : .finish,
                                         at: now, zone: zone, access: access)
        #if DEBUG
        Self.didCommit?()
        #endif
        return (entry, images)
    }
}
