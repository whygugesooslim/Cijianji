import DiaryDomain
import Foundation
import Observation

@MainActor @Observable
final class FolderSync {
    static let setupGuide = "首台设备在 iCloud 云盘选一个专用空文件夹。其他设备选同一个文件夹，使用同一把同步恢复密钥。"

    struct Destination: Equatable {
        let link: FolderLink
        let id: String

        // For comparison only. The full marker and key still authorize the folder.
        var number: String { String(id.prefix(8)).uppercased() }
        var guidance: String {
            link.location == .local
                ? "本机文件夹不会自动传到其他设备。跨设备同步请选择同一个云盘文件夹。"
                : "请在其他设备核对目录编号。文件服务负责跨设备传递。"
        }
        var title: String {
            switch link.location {
            case .iCloud: "iCloud 云盘 › \(link.name)"
            case .local: "本机 › \(link.name)"
            case .other: "其他位置 › \(link.name)"
            case nil: link.name
            }
        }
    }

    struct Pairing: Identifiable {
        let id = UUID()
        let choice: FolderSelection
        let previous: SyncAgreement.Connection
        let creating: SyncCipher?
        let returning: Bool
        let challenge = Int.random(in: 0..<8)

        var changing: Bool { previous.link != nil && previous.folderID != choice.folderID }
        var destination: Destination { Destination(link: choice.link, id: choice.folderID) }
        var origin: Destination? {
            guard changing, let link = previous.link, let id = previous.folderID else { return nil }
            return Destination(link: link, id: id)
        }
        var action: String {
            if changing { return "更换并同步" }
            return returning ? "继续同步" : "连接并同步"
        }
        var explanation: String {
            let warning = choice.link.location == .local ? "所选文件夹位于本机。" : ""
            if changing {
                return warning + "更换后，本机日记与新文件夹合并，修改和删除也会同步。原文件夹和未合并的记录保留。"
            }
            return warning + "连接后合并本机和文件夹中的日记与附件，修改和删除也会同步。"
        }
    }

    let observer = FolderAccess.Observer()
    private let store: JournalStore
    private let keys: any SyncSecrets
    private(set) var destination: Destination?
    var link: FolderLink? { destination?.link }
    private(set) var savedFolders = Set<String>()
    private(set) var lastFolder: String?
    private(set) var pairing: Pairing?
    private(set) var message: String?
    private(set) var running = false
    private(set) var cleanup: FolderCleanup?
    private(set) var canArchive = false
    private(set) var hasConflicts = false
    private(set) var configuring = false {
        didSet { if !configuring { notifyIfReady() } }
    }
    struct Change {
        enum Status { case complete, partial, paused, previous }
        let date: Date
        let changes: SyncChanges
        var status: Status
    }
    private(set) var lastCheck: Date?
    private(set) var lastChange: Change?
    var checkSummary: String? {
        guard let lastCheck else { return nil }
        let time = lastCheck.formatted(date: .abbreviated, time: .shortened)
        let empty = lastChange == nil || lastChange?.status == .previous
        return "上次核对  \(time)" + (empty && message == nil ? " · 无新变化" : "")
    }

    // A provider notice can immediately trigger a second, empty round.
    // Keep the last actual changes visible, separately from the latest check.
    var changeSummary: String? {
        guard let lastChange else { return nil }
        let changes = lastChange.changes
        var parts = [String]()
        if changes.received > 0 { parts.append("收到 \(changes.received) 篇") }
        if changes.written > 0 { parts.append("写入文件夹 \(changes.written) 篇") }
        if changes.deletions > 0 { parts.append("同步 \(changes.deletions) 条删除记录") }
        if changes.originals > 0, changes.written == 0 { parts.append("写入 \(changes.originals) 份附件") }
        let text = parts.joined(separator: " · ")
        switch lastChange.status {
        case .complete: return text
        case .partial: return "部分完成 · " + text
        case .paused: return "已暂停 · " + text
        case .previous: return "最近变更  \(lastChange.date.formatted(date: .abbreviated, time: .shortened))  " + text
        }
    }
    private enum Mode { case local, automatic, manual }

    private struct Request {
        let mode: Mode
        let access: UUID
        let cleanup: FolderCleanup?
        let didMerge: @MainActor @Sendable () async -> Void
    }

    @ObservationIgnored private var restoring = false
    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private var currentMode: Mode?
    @ObservationIgnored private var transfer: Task<Void, Error>?
    @ObservationIgnored private var revision = 0
    var enabled: Bool { link != nil }
    // Activation and recovery can overlap across windows. A real directory
    // change still requests a follow-up even if this wake-up was handled.
    @ObservationIgnored private(set) var needsCheck = false
    @ObservationIgnored var onCheckReady: (@MainActor () -> Void)?

    private func notifyIfReady() {
        guard needsCheck, active, !limited, !restoring, !configuring, pairing == nil else { return }
        onCheckReady?()
    }

    var limited = false {
        didSet {
            guard limited != oldValue else { return }
            if !limited {
                // A running pass may already have listed the folder. Only a
                // queued manual pass is certain to see the latest arrivals.
                needsCheck = active && pending?.mode != .manual
                notifyIfReady()
                return
            }
            // Pairing, review, cleanup and manual sync belong to the user.
            if currentMode == .automatic { transfer?.cancel() }
            if pending?.mode == .automatic { pending = nil }
        }
    }
    @ObservationIgnored var active = false {
        didSet {
            if active != oldValue { needsCheck = active }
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
        if running, active, !restoring, !configuring, currentMode != .local, enabled {
            // A committed batch will replace this with its exact count.
            message = "本次同步已暂停。"
        }
        cleanup?.progress.cancel()
        transfer?.cancel()
        pending?.cleanup?.progress.cancel()
        pending = nil
    }

    private func drain() async throws {
        let inFlight = transfer
        interrupt()
        _ = await inFlight?.result
        try Task.checkCancellation()
    }

    // A cancellation request alone does not finish an in-flight attachment
    // write. Drain it and keep directory notices from starting a second pass.
    func whileRestoring<T>(_ operation: @MainActor () async throws -> T) async throws -> T {
        guard !restoring, !configuring else { throw JournalFailure.busy }
        restoring = true
        defer { restoring = false; notifyIfReady() }
        // drain() discards the queue. Preserve an interrupted folder check,
        // never a cleanup or another manual command.
        if active, currentMode == .automatic || pending?.mode == .automatic { needsCheck = true }
        try await drain()
        let result = try await operation()
        // A successful restore or repair can itself create work to publish.
        if active { needsCheck = true }
        return result
    }

    func cancelPairing() {
        revision &+= 1
        guard pairing != nil else { return }
        if configuring { transfer?.cancel() }
        pairing = nil
        notifyIfReady()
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

    func select(_ url: URL, for intent: FolderIntent) async {
        // A provider notice can start a pass while the system picker is open.
        // Inspection can overlap it. Only replacing the agreement must wait.
        guard active, !restoring, !configuring, cleanup == nil, pending?.cleanup == nil,
              pairing == nil, store.writing == nil else { return }
        configuring = true
        defer { configuring = false }
        let ticket = revision
        message = nil
        do {
            let choice = try await FolderVault.inspect(url, for: intent)
            let current = try await store.agreement()
            try check(ticket)
            if intent == .renew, current?.link == nil || current?.folderID != choice.folderID {
                throw FolderFailure.wrongSelection
            }
            let known = choice.verifier != nil ? try await keys.load(choice.folderID) : nil
            try check(ticket)
            if let known, let verifier = choice.verifier { try known.confirm(verifier) }
            pairing = Pairing(choice: choice, previous: .init(current),
                              creating: choice.verifier == nil ? SyncCipher(folderID: choice.folderID) : nil,
                              returning: known != nil)
        } catch {
            if ticket == revision && !Task.isCancelled { message = Self.explanation(error) }
        }
    }

    func confirm(_ request: Pairing, input: String) async throws {
        guard active, !restoring, !running, !configuring, pairing?.id == request.id else { throw CancellationError() }
        configuring = true
        defer { transfer = nil; configuring = false }
        let ticket = revision
        let task = Task { try await connect(request, input: input, ticket: ticket) }
        transfer = task
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func connect(_ request: Pairing, input: String, ticket: Int) async throws {
        try check(ticket)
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
        guard try await SyncAgreement.Connection(store.agreement()) == request.previous else {
            throw FolderFailure.changedFolder
        }
        try check(ticket)
        let selected = try await FolderVault.connect(request.choice, cipher: cipher)
        try check(ticket)
        if !request.returning {
            if request.previous.folderID == id {
                try await store.prepareKeyRecovery(replacing: request.previous)
                try check(ticket)
            }
            try await keys.save(cipher)
        }
        try check(ticket)
        try await store.chooseSync(folderID: id, link: selected, reselected: request.returning, replacing: request.previous)
        // Once committed, keep the UI and the store on the same connection.
        if request.changing {
            canArchive = false
            hasConflicts = false
        }
        destination = Destination(link: selected, id: id)
        // Both platforms start a manual sync after confirming a connection.
        needsCheck = false
        savedFolders = []
        lastFolder = nil
        pairing = nil
        lastCheck = nil
        lastChange = nil
        message = nil
    }

    func stop() async {
        guard active, !restoring, !configuring, pairing == nil else { return }
        configuring = true
        defer { configuring = false }
        revision &+= 1
        let ticket = revision
        do {
            try await drain()
            try check(ticket)
            guard let plan = try await store.agreement() else { return }
            let saved = try? await keys.savedFolders()
            try check(ticket)
            try await store.chooseSync(folderID: plan.folderID, link: nil, replacing: .init(plan))
            destination = nil
            needsCheck = false
            savedFolders = saved ?? []
            lastFolder = plan.folderID
            canArchive = false
            hasConflicts = false
            message = nil
            lastCheck = nil
            lastChange = nil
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
        defer { transfer = nil; configuring = false }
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
        guard active, !Task.isCancelled, let access = store.media.session.openID else { return }
        guard !restoring, !configuring, pairing == nil else {
            if !manual && !limited { needsCheck = true }
            return
        }
        // A local check requested while limited must stay local even if the
        // window resumes before it runs. Resuming brings its own request.
        needsCheck = false
        let mode: Mode = manual || requested != nil ? .manual : (limited ? .local : .automatic)
        var request = Request(mode: mode, access: access, cleanup: requested, didMerge: didMerge)
        guard !running else {
            // One follow-up covers all notices. A picker can return during an
            // observer pass, including while its transfer is being cancelled.
            guard pending?.cleanup == nil, requested == nil || cleanup == nil else { return }
            if mode == .manual || pending?.mode != .manual { pending = request }
            return
        }
        running = true
        defer { transfer = nil; currentMode = nil; running = false; cleanup = nil; pending = nil }
        var first = true
        while true {
            cleanup = request.cleanup
            currentMode = request.mode
            let task = Task(priority: request.mode == .manual ? .userInitiated : .utility) { [request] in
                try await synchronize(request)
            }
            transfer = task
            do {
                // Cancelling the observer cancels its own pass, not the next
                // caller's request. interrupt() still stops the entire queue.
                if first {
                    try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                } else {
                    try await task.value
                }
            } catch is CancellationError {
                // A stopped check must not replace the last successful check time.
            } catch JournalFailure.busy {
                // Finishing the current writing session schedules another pass.
            } catch {
                if !task.isCancelled, active, request.access == store.media.session.openID {
                    message = Self.explanation(error)
                    switch error {
                    case FolderFailure.writingConflict, FolderFailure.sealConflict: hasConflicts = true
                    default: _ = try? await conflictDays()
                    }
                }
            }
            guard let next = pending else { break }
            guard active, !restoring, !configuring, pairing == nil else {
                // A folder picker can interrupt a follow-up after it was queued.
                if active && !limited { needsCheck = true }
                break
            }
            pending = nil
            request = next
            first = false
        }
    }

    private func synchronize(_ request: Request) async throws {
        func checkAccess() throws {
            try Task.checkCancellation()
            guard request.access == store.media.session.openID else { throw CancellationError() }
        }
        try checkAccess()
        let plan = try await store.agreement()
        try checkAccess()
        guard let plan, let selected = plan.link else {
            destination = nil
            lastCheck = nil
            lastChange = nil
            return
        }
        let selectedDestination = Destination(link: selected, id: plan.folderID)
        if destination != selectedDestination {
            lastCheck = nil
            lastChange = nil
        }
        destination = selectedDestination
        if request.mode == .local {
            // Rebuild the local review affordance without waking a provider.
            if !hasConflicts, try await store.hasIncomingWriting() {
                try checkAccess()
                _ = try? await conflictDays()
            }
            return
        }
        let saved = try await keys.load(plan.folderID)
        try checkAccess()
        guard let key = saved else {
            message = "请重新选择原文件夹并输入同步恢复密钥。本机日记已保留。"
            return
        }
        let folder = try await FolderVault.open(selected, observer: observer)
        try checkAccess()
        let target = Destination(link: folder.link, id: plan.folderID)
        if selected != folder.link {
            try await folder.verify(key)
            try checkAccess()
            try await store.chooseSync(folderID: plan.folderID, link: folder.link, replacing: .init(plan))
            try checkAccess()
            destination = target
        }
        var changes = SyncChanges()
        var result: CleanupResult?
        var failure: Error?
        do {
            try await store.synchronize(with: folder, cipher: key, constrained: limited,
                                        preparingCleanup: request.cleanup != nil, changes: &changes) {
                // Committed days remain visible even when pressure cancels the
                // rest of this pass. Preserve authorization and wait for refresh.
                await Task { @MainActor in
                    guard self.active, self.destination == target,
                          self.store.media.session.openID == request.access else { return }
                    await request.didMerge()
                }.value
            }
            try checkAccess()
            if let cleanup = request.cleanup {
                result = try await store.tidy(folder, cipher: key, request: cleanup)
            }
        } catch JournalFailure.busy {
            failure = CancellationError()
        } catch { failure = error }

        // Cancellation stops further work, not the accounting for committed
        // batches. Never publish their totals into a different session or folder.
        guard request.access == store.media.session.openID else { throw CancellationError() }
        guard let current = try await store.agreement(), request.access == store.media.session.openID,
              destination == target, current.folderID == target.id, current.link == target.link else {
            throw CancellationError()
        }
        if Task.isCancelled { failure = CancellationError() }
        if let failure {
            if changes != SyncChanges() {
                let paused = failure is CancellationError
                lastChange = Change(date: .now, changes: changes, status: paused ? .paused : .partial)
                if paused { message = nil }
            }
            throw failure
        }
        let completed = Date()
        if changes == SyncChanges() { lastChange?.status = .previous }
        else { lastChange = Change(date: completed, changes: changes, status: .complete) }
        hasConflicts = false
        let candidates = current.candidates ?? 0
        lastCheck = completed
        canArchive = candidates > 0
        if let result {
            message = result.removed.isEmpty ? "整理完成。" : "已整理 \(result.removed.count) 个旧批次。"
            if !result.archived.isEmpty { message = (message ?? "") + "另存了 \(result.archived.count) 份未引用附件。" }
            return
        }
        message = candidates > 0 ? "有 \(candidates) 份附件已超过 30 天未被引用，仍保留在文件夹里。" : nil
    }
}
