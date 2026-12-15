import Foundation
import Network
import Observation

@MainActor @Observable
final class CloudSync {
    private let remote = CloudVault()
    private let store: JournalStore
    private(set) var enabled = false
    private(set) var running = false
    private(set) var account: String?
    struct Invitation: Identifiable {
        let id: String
        let changed: Bool
    }
    var invitation: Invitation?
    private(set) var message: String?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var transfer: Task<Bool, Error>?
    @ObservationIgnored var active = false {
        didSet {
            if !active {
                pending = false
                transfer?.cancel()
            }
        }
    }

    init(store: JournalStore) { self.store = store }

    func choose(_ flag: Bool, for expected: String) async {
        guard !running, expected == account else { return }
        running = true
        defer { running = false }
        do {
            if flag {
                guard try await remote.accountID() == expected else { throw CloudVault.Failure.changedAccount }
            }
            try await store.chooseSync(enabled: flag, account: expected)
            enabled = flag
            invitation = nil
            message = nil
        } catch { message = error.localizedDescription }
    }

    func update() async -> Bool {
        guard active, !Task.isCancelled else { return false }
        guard !running else { pending = true; return false }
        running = true
        defer { transfer = nil; running = false }
        var changed = false
        repeat {
            pending = false
            let task = Task { try await synchronize() }
            transfer = task
            do {
                if try await task.value { changed = true }
            } catch JournalFailure.busy {
                // The end of the active writing session triggers the next sync.
            } catch {
                if !task.isCancelled { message = error.localizedDescription }
            }
        } while active && pending
        return active && changed
    }

    private func synchronize() async throws -> Bool {
        let current = try await store.agreement()
        try Task.checkCancellation()
        let available = await remote.available()
        try Task.checkCancellation()
        guard available else {
            invitation = nil
            account = current?.enabled == true ? current?.account : nil
            enabled = current?.enabled == true
            message = "iCloud 暂不可用，日记保存在本机。"
            return false
        }
        let id = try await remote.accountID()
        try Task.checkCancellation()
        account = id
        message = nil
        guard current?.account == id else {
            enabled = false
            invitation = Invitation(id: id, changed: current != nil)
            return false
        }
        invitation = nil
        enabled = current?.enabled == true
        guard enabled else { return false }
        try await store.synchronize(with: remote)
        return !Task.isCancelled
    }

    func watchConnectivity(whenConnected: () -> Void) async {
        guard enabled else { return }
        let monitor = NWPathMonitor()
        let statuses = AsyncStream<Bool>(bufferingPolicy: .bufferingNewest(1)) { pipe in
            monitor.pathUpdateHandler = { pipe.yield($0.status == .satisfied) }
            monitor.start(queue: DispatchQueue(label: "Diary.Connection"))
            pipe.onTermination = { _ in monitor.cancel() }
        }
        var previous: Bool?
        for await connected in statuses {
            if connected && previous == false { whenConnected() }
            previous = connected
        }
    }
}
