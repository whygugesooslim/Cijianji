import Foundation
import Network
import Observation

@MainActor @Observable
final class CloudSync {
    private let remote: any JournalCloud
    private let keys: any CloudSecrets
    @ObservationIgnored private var revision = 0
    private let store: JournalStore
    private(set) var enabled = false
    private(set) var running = false
    private(set) var account: String?
    struct Invitation: Identifiable {
        let id: String
        let changed: Bool
    }
    var invitation: Invitation?
    struct Pairing: Identifiable {
        let id = UUID()
        let account: String
        let creating: CloudCipher?
        let challenge = Int.random(in: 0..<8)
    }
    var pairing: Pairing?
    private(set) var message: String?
    @ObservationIgnored private var pendingManual: Bool?
    @ObservationIgnored private var transfer: Task<Void, Error>?
    var limited = false {
        didSet { if limited && !oldValue { interrupt() } }
    }
    @ObservationIgnored var active = false {
        didSet {
            if !active { invalidateRequest() }
        }
    }

    init(store: JournalStore, remote: any JournalCloud = CloudVault(), keys: any CloudSecrets = CloudKeychain()) {
        self.store = store
        self.remote = remote
        self.keys = keys
    }

    private func validate(_ expected: String, ticket: Int, request: UUID? = nil) throws {
        try Task.checkCancellation()
        guard active, ticket == revision, expected == account, pairing?.id == request else {
            throw CloudVault.Failure.changedAccount
        }
    }

    func interrupt() {
        transfer?.cancel()
        pendingManual = nil
    }

    private func invalidateRequest() {
        revision &+= 1
        // A pairing RPC may return long after the account changed. Let
        // the new account be discovered without waiting for that response.
        if transfer == nil { running = false }
        interrupt()
    }

    func accountChanged() async {
        invalidateRequest()
        message = nil
        account = nil
        enabled = false
        invitation = nil
        pairing = nil
        await remote.invalidate()
    }

    func choose(_ flag: Bool, for expected: String) async {
        guard active, !running, pairing == nil, expected == account else { return }
        let ticket = revision
        running = true
        defer { if ticket == revision { running = false } }
        invitation = nil
        message = nil
        do {
            if flag {
                guard try await remote.accountID() == expected else { throw CloudVault.Failure.changedAccount }
                try validate(expected, ticket: ticket)
                let known = try await keys.load(expected)
                try validate(expected, ticket: ticket)
                let verifier = try await remote.verifier()
                try validate(expected, ticket: ticket)
                if let verifier {
                    if known == nil || (try? known?.confirm(verifier)) == nil {
                        pairing = Pairing(account: expected, creating: nil)
                        return
                    }
                } else {
                    let current = try await store.agreement()
                    try validate(expected, ticket: ticket)
                    guard known == nil, !(current?.format == 2 && current?.account == expected && current?.enabled == true)
                    else { throw CloudVault.Failure.resetKeys }
                    pairing = Pairing(account: expected, creating: CloudCipher(account: expected))
                    return
                }
            }
            try validate(expected, ticket: ticket)
            try await store.chooseSync(enabled: flag, account: expected)
            try validate(expected, ticket: ticket)
            enabled = flag
        } catch {
            if ticket == revision && !Task.isCancelled { message = error.localizedDescription }
        }
    }

    func confirm(_ request: Pairing, input: String) async throws {
        guard !running, active, pairing?.id == request.id, account == request.account else {
            throw CloudVault.Failure.changedAccount
        }
        let ticket = revision
        running = true
        defer { if ticket == revision { running = false } }
        func check() throws { try validate(request.account, ticket: ticket, request: request.id) }
        guard try await remote.accountID() == request.account else { throw CloudVault.Failure.changedAccount }
        try check()
        let cipher: CloudCipher
        if let fresh = request.creating {
            guard RecoveryCode.normalized(input) == fresh.groups[request.challenge] else { throw LockIssue.wrongGroup }
            try await remote.enroll(fresh)
            cipher = fresh
        } else {
            cipher = try CloudCipher(account: request.account, recovery: input)
            guard let verifier = try await remote.verifier() else { throw CloudVault.Failure.resetKeys }
            try cipher.confirm(verifier)
        }
        try check()
        try await keys.save(cipher)
        try check()
        try await store.chooseSync(enabled: true, account: request.account)
        try check()
        pairing = nil
        enabled = true
        message = nil
    }

    func update(manual: Bool, didMerge: @escaping @MainActor @Sendable () async -> Void) async {
        guard active, pairing == nil, !Task.isCancelled else { return }
        // Still discover an account on first launch, so Settings works even
        // when the phone has been in Low Power Mode since installation.
        guard manual || !limited || account == nil else { return }
        guard !running else {
            if transfer != nil { pendingManual = manual || pendingManual == true }
            return
        }
        running = true
        defer { transfer = nil; running = false }
        var nextManual = manual
        repeat {
            pendingManual = nil
            let task = Task { [nextManual] in try await synchronize(manual: nextManual, didMerge: didMerge) }
            transfer = task
            do {
                try await task.value
            } catch JournalFailure.busy {
                // The end of the active writing session triggers the next sync.
            } catch {
                if !task.isCancelled { message = error.localizedDescription }
            }
            guard let pendingManual else { break }
            nextManual = pendingManual
        } while active && pairing == nil && (nextManual || !limited || account == nil)
    }

    private func synchronize(manual: Bool, didMerge: @MainActor @Sendable () async -> Void) async throws {
        let current = try await store.agreement()
        try Task.checkCancellation()
        let available = await remote.available()
        try Task.checkCancellation()
        guard available else {
            invitation = nil
            account = current?.enabled == true ? current?.account : nil
            enabled = current?.enabled == true
            message = "iCloud 暂不可用，日记保存在本机。"
            return
        }
        let id = try await remote.accountID()
        try Task.checkCancellation()
        account = id
        message = nil
        guard current?.account == id, current?.format == 2 else {
            enabled = false
            invitation = Invitation(id: id, changed: current != nil && current?.account != id)
            return
        }
        invitation = nil
        enabled = current?.enabled == true
        guard enabled, manual || !limited else { return }
        let stored = try await keys.load(id)
        try Task.checkCancellation()
        guard let key = stored else {
            enabled = false
            message = "需输入同步恢复密钥。本机日记已保留，请重新开启同步。"
            return
        }
        do {
            try await store.synchronize(with: remote, cipher: key, constrained: limited, didMerge: didMerge)
        } catch let reason as CloudVault.Failure {
            try Task.checkCancellation()
            if reason == .invalidSecret || reason == .resetKeys { enabled = false }
            throw reason
        }
        let candidates = try await store.agreement()?.candidates
        try Task.checkCancellation()
        if let count = candidates, count > 0 {
            message = "有 \(count) 份云端附件已超过 30 天未被引用，仍保留原件。"
        } else {
            message = "正文和附件在本机加密后同步。新设备需要独立的同步恢复密钥。"
        }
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
