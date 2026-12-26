import Foundation
import Observation

@MainActor @Observable
final class FolderSync {
    struct Pairing: Identifiable {
        let id = UUID()
        let choice: FolderSelection
        let creating: SyncCipher?
        let returning: Bool
        let challenge = Int.random(in: 0..<8)
    }

    let observer = FolderAccess.Observer()
    private let store: JournalStore
    private let keys: any SyncSecrets
    private(set) var link: FolderLink?
    private(set) var savedFolders = Set<String>()
    private(set) var lastFolder: String?
    private(set) var pairing: Pairing?
    private(set) var message: String?
    private(set) var running = false
    private(set) var cleanup: FolderCleanup?
    private(set) var canArchive = false
    private(set) var hasConflicts = false
    private(set) var configuring = false
    private(set) var lastCheck: Date?
    @ObservationIgnored private var restoring = false
    @ObservationIgnored private var pendingManual: Bool?
    @ObservationIgnored private var pendingCleanup: FolderCleanup?
    @ObservationIgnored private var transfer: Task<Void, Error>?
    @ObservationIgnored private var revision = 0
    var enabled: Bool { link != nil }
    var limited = false {
        didSet { if limited && !oldValue { interrupt() } }
    }
    @ObservationIgnored var active = false {
        didSet {
            if !active {
                revision &+= 1
                hasConflicts = false
                interrupt()
            }
        }
    }

    init(store: JournalStore, keys: any SyncSecrets = SyncKeychain()) {
        self.store = store
        self.keys = keys
    }

    func interrupt() {
        cleanup?.progress.cancel()
        transfer?.cancel()
        pendingCleanup?.progress.cancel()
        pendingCleanup = nil
        pendingManual = nil
    }

    // A cancellation request alone does not finish an in-flight attachment
    // write. Drain it and keep directory notices from starting a second pass.
    func whileRestoring<T>(_ operation: @MainActor () async throws -> T) async throws -> T {
        guard !restoring, !configuring else { throw JournalFailure.busy }
        restoring = true
        defer { restoring = false }
        let runningTask = transfer
        interrupt()
        _ = await runningTask?.result
        try Task.checkCancellation()
        return try await operation()
    }

    func cancelPairing() {
        revision &+= 1
        pairing = nil
    }

    private func check(_ ticket: Int) throws {
        try Task.checkCancellation()
        guard active, revision == ticket else { throw CancellationError() }
    }

    static func explanation(_ error: Error) -> String {
        // Underlying provider errors may contain the full private path.
        if let failure = error as? FolderFailure { return failure.localizedDescription }
        if let issue = error as? LockIssue { return issue.localizedDescription }
        if let failure = error as? JournalFailure {
            switch failure {
            case .unavailableMedia: return failure.localizedDescription
            case .invalid: return FolderFailure.invalidObject.localizedDescription
            default: break
            }
        }
        if let error = error as? CocoaError {
            switch error.code {
            case .fileReadNoPermission, .fileWriteNoPermission, .fileReadNoSuchFile, .fileNoSuchFile:
                return FolderFailure.access.localizedDescription
            case .fileWriteOutOfSpace: return "储存空间不足，腾出空间后再同步。"
            default: break
            }
        }
        return FolderFailure.unavailable.localizedDescription
    }

    func select(_ url: URL) async {
        guard active, !restoring, !configuring, !running, store.writing == nil else { return }
        configuring = true
        defer { configuring = false }
        let ticket = revision
        message = nil
        do {
            let choice = try await FolderVault.inspect(url)
            let current = try await store.agreement()
            try check(ticket)
            if let current, current.link != nil, current.folderID != choice.folderID {
                throw FolderFailure.changedFolder
            }
            let known = try await keys.load(choice.folderID)
            try check(ticket)
            if let known, let verifier = choice.verifier { try known.confirm(verifier) }
            pairing = Pairing(choice: choice,
                              creating: choice.verifier == nil ? SyncCipher(folderID: choice.folderID) : nil,
                              returning: known != nil)
        } catch {
            if ticket == revision && !Task.isCancelled { message = Self.explanation(error) }
        }
    }

    func confirm(_ request: Pairing, input: String) async throws {
        guard active, !restoring, !running, !configuring, pairing?.id == request.id else { throw CancellationError() }
        configuring = true
        defer { configuring = false }
        let ticket = revision
        let id = request.choice.folderID
        let cipher: SyncCipher
        if let fresh = request.creating {
            guard RecoveryCode.normalized(input) == fresh.groups[request.challenge] else { throw LockIssue.wrongGroup }
            cipher = fresh
        } else if request.returning {
            guard let existing = try await keys.load(id) else { throw FolderFailure.invalidSecret }
            cipher = existing
        } else {
            cipher = try SyncCipher(folderID: id, recovery: input)
        }
        // A writer may have entered after folder selection. Fail before
        // creating the folder identity or saving its secret.
        guard store.writing == nil, await store.session == nil else { throw JournalFailure.busy }
        try check(ticket)
        let selected = try await FolderVault.connect(request.choice, cipher: cipher)
        try check(ticket)
        if !request.returning { try await keys.save(cipher) }
        try check(ticket)
        try await store.chooseSync(folderID: id, link: selected, recoverGaps: request.returning)
        try check(ticket)
        link = selected
        savedFolders = []
        lastFolder = nil
        pairing = nil
        lastCheck = nil
        message = nil
    }

    func stop() async {
        guard active, !restoring, !configuring, pairing == nil else { return }
        configuring = true
        defer { configuring = false }
        interrupt()
        let ticket = revision
        do {
            guard let plan = try await store.agreement() else { return }
            let saved = try? await keys.savedFolders()
            try check(ticket)
            try await store.chooseSync(folderID: plan.folderID, link: nil)
            link = nil
            savedFolders = saved ?? []
            lastFolder = plan.folderID
            canArchive = false
            hasConflicts = false
            message = nil
            lastCheck = nil
        } catch {
            if ticket == revision { message = Self.explanation(error) }
        }
    }

    // Fetch attributes while the parent drawer opens, before measuring the
    // folder page. Never load recovery material just to lay out a button.
    func prepareKeyOptions() async {
        guard active, !enabled, !configuring, pairing == nil else { return }
        let ticket = revision
        do {
            let plan = try await store.agreement()
            guard plan?.link == nil else { return }
            let saved = try await keys.savedFolders()
            try check(ticket)
            guard !enabled, !configuring else { return }
            savedFolders = saved
            lastFolder = plan?.folderID
        } catch {
            if ticket == revision && !Task.isCancelled { message = Self.explanation(error) }
        }
    }

    func forget(_ confirmed: Set<String>) async {
        guard active, !enabled, !running, !restoring, !configuring, pairing == nil, !confirmed.isEmpty else { return }
        configuring = true
        defer { configuring = false }
        let ticket = revision
        do {
            guard try await store.agreement()?.link == nil else { return }
            for id in confirmed {
                try check(ticket)
                try await keys.remove(id)
                savedFolders.remove(id)
            }
            message = nil
        } catch {
            if ticket == revision { message = Self.explanation(error) }
        }
    }

    private func reviewAccess(_ ticket: Int) async throws -> (FolderLink, SyncCipher) {
        try check(ticket)
        guard let plan = try await store.agreement(), let selected = plan.link,
              let cipher = try await keys.load(plan.folderID) else { throw FolderFailure.access }
        try check(ticket)
        return (selected, cipher)
    }

    func conflictDays() async throws -> [Day] {
        let ticket = revision
        let (_, cipher) = try await reviewAccess(ticket)
        let days = try await store.conflictDays(cipher: cipher)
        try check(ticket)
        hasConflicts = !days.isEmpty
        return days
    }

    func review(_ day: Day) async throws -> WritingReview {
        let ticket = revision
        let (_, cipher) = try await reviewAccess(ticket)
        let result = try await store.review(day, cipher: cipher)
        try check(ticket)
        return result
    }

    func keepAll(_ review: WritingReview) async throws {
        guard !restoring, !configuring, !running, pairing == nil else { throw JournalFailure.busy }
        configuring = true
        defer { configuring = false; transfer = nil }
        let ticket = revision
        let task = Task {
            let (selected, cipher) = try await reviewAccess(ticket)
            let folder = try await FolderVault.open(selected, observer: observer)
            try check(ticket)
            try await store.keepAll(review, with: folder, cipher: cipher)
            let remaining = try? await store.conflictDays(cipher: cipher)
            guard active, revision == ticket else { return }
            hasConflicts = remaining?.isEmpty == false
            message = nil
        }
        transfer = task
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func update(manual: Bool, cleanup requested: FolderCleanup? = nil,
                didMerge: @escaping @MainActor @Sendable () async -> Void) async {
        guard active, !restoring, !configuring, pairing == nil, !Task.isCancelled else { return }
        guard !running else {
            // An observer can start a pass while Files is still open.
            if let requested, cleanup == nil && pendingCleanup == nil { pendingCleanup = requested }
            pendingManual = manual || pendingManual == true
            return
        }
        running = true
        defer { transfer = nil; running = false; cleanup = nil; pendingCleanup = nil }
        cleanup = requested
        var nextManual = manual
        repeat {
            pendingManual = nil
            let task = Task(priority: nextManual ? .userInitiated : .utility) { [nextManual] in
                try await synchronize(manual: nextManual, didMerge: didMerge)
            }
            transfer = task
            do {
                try await task.value
            } catch JournalFailure.busy {
                // Finishing the current writing session schedules another pass.
            } catch {
                if !task.isCancelled {
                    message = Self.explanation(error)
                    switch error {
                    case FolderFailure.writingConflict, FolderFailure.sealConflict: hasConflicts = true
                    default: _ = try? await conflictDays()
                    }
                }
            }
            cleanup = pendingCleanup
            pendingCleanup = nil
            guard let pendingManual else { break }
            nextManual = pendingManual
        } while active && !configuring && pairing == nil && (nextManual || !limited)
    }

    private func synchronize(manual: Bool, didMerge: @MainActor @Sendable () async -> Void) async throws {
        let plan = try await store.agreement()
        try Task.checkCancellation()
        link = plan?.link
        guard let plan, let selected = plan.link else { return }
        if !manual && limited {
            // Rebuild the local review affordance without waking a provider.
            if !hasConflicts, try await store.hasIncomingWriting() { _ = try? await conflictDays() }
            return
        }
        guard let key = try await keys.load(plan.folderID) else {
            message = "请重新选择原文件夹并输入同步恢复密钥。本机日记已保留。"
            return
        }
        try Task.checkCancellation()
        let folder = try await FolderVault.open(selected, observer: observer)
        try Task.checkCancellation()
        if selected != folder.link {
            try await folder.verify(key)
            try Task.checkCancellation()
            try await store.chooseSync(folderID: plan.folderID, link: folder.link)
            link = folder.link
        }
        try await store.synchronize(with: folder, cipher: key, constrained: limited,
                                    preparingCleanup: cleanup != nil, didMerge: didMerge)
        hasConflicts = false
        let result: CleanupResult?
        if let cleanup {
            result = try await store.tidy(folder, cipher: key, request: cleanup)
        } else { result = nil }
        let candidates = try await store.agreement()?.candidates ?? 0
        try Task.checkCancellation()
        lastCheck = .now
        canArchive = candidates > 0
        if let result {
            message = "已减少 \(result.removed.count - result.added.count) 个旧批次。"
            if !result.archived.isEmpty { message = (message ?? "") + "另存了 \(result.archived.count) 份未引用附件。" }
            return
        }
        message = candidates > 0 ? "有 \(candidates) 份附件已超过 30 天未被引用，仍保留在文件夹里。" : nil
    }
}
