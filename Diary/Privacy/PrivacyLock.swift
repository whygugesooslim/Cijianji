import CryptoKit
import Foundation
import LocalAuthentication
import Observation
import Security

enum LockIssue: LocalizedError, Equatable {
    case unavailable, faceUnavailable, faceLocked, faceFailed, invalidPassword, invalidKey, wrongGroup, expired

    case waiting(Int)

    var errorDescription: String? {
        switch self {
        case .unavailable: "暂时无法读取钥匙串，请解锁 iPhone 后重试。"
        case .faceUnavailable: "请先在 iPhone 设置中启用面容 ID，并允许「\(DiaryApp.displayName)」使用。"
        case .faceLocked: "面容 ID 暂时锁定，请用设备密码解锁 iPhone 后重试。"
        case .faceFailed: "面容 ID 验证未通过，请重试。"
        case .invalidPassword: "日记密码有误。"
        case .invalidKey: "恢复密钥有误。"
        case .wrongGroup: "请核对这一组字符。"
        case .expired: "请重新验证。"
        case let .waiting(seconds): "请在 \(seconds) 秒后再试。"
        }
    }
}

protocol CredentialStorage: Actor {
    func load() throws -> LockCredential?
    func set(_ credential: LockCredential?) throws
}

actor DeviceCredentials: CredentialStorage {
    static func checkDeletion(_ status: OSStatus) throws {
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LockIssue.unavailable }
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Diary") + ".applock",
         kSecAttrAccount as String: "local-v1"]
    }

    func load() throws -> LockCredential? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw LockIssue.unavailable }
        return try JSONDecoder().decode(LockCredential.self, from: data)
    }

    func set(_ credential: LockCredential?) throws {
        guard let credential else {
            try Self.checkDeletion(SecItemDelete(query as CFDictionary))
            return
        }
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: try JSONEncoder().encode(credential)
        ]
        let result = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            let item = query.merging(attributes) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw LockIssue.unavailable }
        } else if result != errSecSuccess {
            throw LockIssue.unavailable
        }
    }
}

struct RecoveryCard {
    let groups: [String]
    let challenge: Int

    init(_ code: RecoveryCode) {
        groups = code.groups
        challenge = Int.random(in: groups.indices)
    }
}

enum LockProof: Sendable {
    case firstSetup
    case password(String)
    case recovery(String)
}

@MainActor @Observable
final class PrivacyLock {
    enum Status { case starting, unavailable, locked, open }
    private(set) var status: Status = .starting
    private(set) var mounted = false
    private(set) var concealed = false
    private(set) var busy = false
    private(set) var conversion: Progress?
    private(set) var revision = 0
    private(set) var unlockNotice: String?

    private var credential: LockCredential?
    var settingUp = false
    var enabled: Bool { credential != nil }
    var kind: PasswordKind { credential?.kind ?? .sixDigits }
    var covered: Bool { status != .open || ((enabled || settingUp) && concealed) }

    // A visible view owns its bitmap. The cache alone cannot revoke it or
    // know which pictures to restore before the separate privacy window exits.
    private struct VisibleMedia {
        let clear: @MainActor () -> Void
        let restore: @MainActor () async -> Void
    }
    @ObservationIgnored private var visibleMedia: [UUID: VisibleMedia] = [:]
    @ObservationIgnored private var restoring: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var awaySince: ContinuousClock.Instant?
    @ObservationIgnored let access = VaultSession()
    @ObservationIgnored weak var store: JournalStore? {
        didSet { registered = store?.hadRecoveryKey == true }
    }
    private var registered = false
    var hasRecoveryKey: Bool { enabled || registered }
    @ObservationIgnored private var pending: (credential: LockCredential, answer: String, master: SymmetricKey)?
    @ObservationIgnored private let storage: any CredentialStorage
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let verifyFace: @MainActor () async throws -> Bool

    init(now: @escaping @MainActor () -> Date = { .now },
         storage: any CredentialStorage = DeviceCredentials(),
         verifyFace: @escaping @MainActor () async throws -> Bool = PrivacyLock.faceID) {
        self.storage = storage
        self.now = now
        self.verifyFace = verifyFace
    }

    private static func faceID() async throws -> Bool {
        let face = LAContext()
        defer { face.invalidate() }
        face.localizedFallbackTitle = ""
        let policy = LAPolicy.deviceOwnerAuthenticationWithBiometrics
        var reason: NSError?
        guard face.canEvaluatePolicy(policy, error: &reason), face.biometryType == .faceID else {
            throw faceError(reason, fallback: .faceUnavailable)
        }
        do {
            return try await face.evaluatePolicy(policy, localizedReason: "验证面容与独立日记密码")
        } catch {
            throw faceError(error, fallback: .faceFailed)
        }
    }

    static func faceError(_ error: Error?, fallback: LockIssue) -> Error {
        switch (error as? LAError)?.code {
        case .biometryLockout: LockIssue.faceLocked
        case .userCancel, .systemCancel, .appCancel: CancellationError()
        case .biometryNotEnrolled, .biometryNotAvailable: LockIssue.faceUnavailable
        default: fallback
        }
    }

    func start() async {
        guard status == .starting || status == .unavailable, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            credential = try await storage.load()
            if enabled { lockNow() } else { open() }
        } catch {
            // A locked or corrupt Keychain must never be read as an opt-out.
            status = .unavailable
        }
    }

    func deactivate() { concealed = true }

    func leave(at time: ContinuousClock.Instant = .now, protectedData: Bool = true) {
        concealed = true
        if awaySince == nil {
            awaySince = time
            invalidate()
        }
        if !protectedData { lockNow() }
    }

    // Run before showing the scene and again on activation. Neither a live clock
    // nor a running process is required during the time spent in the background.
    func checkReturn(at time: ContinuousClock.Instant = .now, protectedData: Bool) {
        let expired = awaySince.map { $0.duration(to: time) >= .seconds(60) } ?? false
        if !protectedData || (expired && enabled && status == .open) { lockNow() }
    }

    func activate(at time: ContinuousClock.Instant = .now, protectedData: Bool) {
        checkReturn(at: time, protectedData: protectedData)
        awaySince = nil
        concealed = !protectedData
    }

    // If suspension hid the loss of file access, its restoration is still a
    // boundary. Unlocking the device never authenticates the diary itself.
    func protectedDataReturned(active: Bool) {
        if enabled || settingUp { lockNow() }
        if active { activate(protectedData: true) }
    }

    func trackMedia(_ id: UUID, clear: @escaping @MainActor () -> Void,
                    restore: @escaping @MainActor () async -> Void) {
        visibleMedia[id] = VisibleMedia(clear: clear, restore: restore)
    }

    func forgetMedia(_ id: UUID) {
        restoring.removeValue(forKey: id)?.cancel()
        visibleMedia.removeValue(forKey: id)
    }

    func lockNow(notice: String? = nil) {
        invalidate()
        if enabled {
            unlockNotice = notice
            status = .locked
            access.lock()
            DiaryImages.purgeAll()
            for view in visibleMedia.values { view.clear() }
            if let store { Task { await store.closeIfLocked() } }
        }
    }

    private func invalidate() {
        revision += 1
        for task in restoring.values { task.cancel() }
        restoring.removeAll()
        pending = nil
    }

    private func open() {
        unlockNotice = nil
        status = .open
        mounted = true
    }

    private func resume(_ master: SymmetricKey, ticket: Int) async throws {
        do {
            try validate(ticket)
            access.activate(master)
            try await store?.resume()
            try validate(ticket)
            if status == .locked && mounted {
                // Decoding shares the ordinary one/two-slot queue. A second
                // lock cancels all participants and invalidates this ticket.
                restoring = visibleMedia.mapValues { view in Task { await view.restore() } }
                for task in restoring.values { await task.value }
                restoring.removeAll()
                try validate(ticket)
            }
            open()
        } catch {
            // A new revision clears the input fields. Keep the reason on the new panel.
            lockNow(notice: ticket == revision ? "暂时无法打开日记库。原件已保留，请重新解锁。" : nil)
            throw error
        }
    }

    private func validate(_ ticket: Int) throws {
        guard ticket == revision, awaySince == nil, !Task.isCancelled else { throw LockIssue.expired }
    }

    var retryDate: Date? { credential?.attempts?.until }

    var waitSeconds: Int {
        guard let until = retryDate else { return 0 }
        return Int(max(0, min(300, ceil(until.timeIntervalSince(now())))))
    }

    private func noteFailure(_ current: LockCredential) async throws {
        var next = current
        // Persist with the device-only wrapped key. Three failures start the
        // wait at five seconds. Full authentication clears the count.
        let count = min(9, max(0, current.attempts?.failures ?? 0)) + 1
        let delay = count < 3 ? 0 : min(300, 5 << (count - 3))
        next.attempts = .init(failures: count, until: delay > 0 ? now().addingTimeInterval(Double(delay)) : nil)
        credential = next
        try await storage.set(next)
    }

    // No previously successful factor can be reused in a different operation.
    private func require(_ proof: LockProof) async throws -> SymmetricKey {
        let ticket = revision
        if case .password = proof, waitSeconds > 0 { throw LockIssue.waiting(waitSeconds) }
        guard try await verifyFace() else { throw LockIssue.faceFailed }
        try validate(ticket)
        switch (credential, proof) {
        case (nil, .firstSetup) where status == .open:
            return SymmetricKey(size: .bits256)
        case let (credential?, .password(value)):
            let result = try await Task.detached(priority: .userInitiated) {
                try credential.master(password: value)
            }.value
            try validate(ticket)
            guard let result else {
                try await noteFailure(credential)
                throw LockIssue.invalidPassword
            }
            if credential.attempts != nil {
                var next = credential
                next.attempts = nil
                try await storage.set(next)
                self.credential = next
                try validate(ticket)
            }
            return result
        case let (credential?, .recovery(value)):
            guard let result = try credential.master(recovery: value) else { throw LockIssue.invalidKey }
            return result
        default:
            throw LockIssue.expired
        }
    }

    func unlock(password: String) async throws {
        guard !busy, status == .locked else { throw LockIssue.expired }
        busy = true
        defer { busy = false }
        let ticket = revision
        let master = try await require(.password(password))
        try validate(ticket)
        if let credential, credential.needsUpgrade {
            let next = try credential.upgraded(master: master)
            try await storage.set(next)
            self.credential = next
        }
        try await resume(master, ticket: ticket)
    }

    // A fresh challenge is issued only for a new or explicitly replaced card.
    func prepare(_ proof: LockProof, password: String, kind: PasswordKind,
                 using card: String = "", replacing: Bool = false) async throws -> RecoveryCard? {
        guard !busy, replacing || kind.accepts(password) else { throw LockIssue.invalidPassword }
        busy = true
        defer { busy = false }
        pending = nil
        let ticket = revision
        let master = try await require(proof)
        try validate(ticket)
        if let current = credential, !replacing {
            let next = try await Task.detached(priority: .userInitiated) {
                try current.changingPassword(to: password, kind: kind, master: master)
            }.value
            try validate(ticket)
            try await install(next, master: master, ticket: ticket)
            return nil
        }
        if replacing {
            guard case .password = proof, enabled, status == .open else { throw LockIssue.expired }
        }
        let reuse = registered && !enabled
        let code: RecoveryCode
        if reuse {
            guard let prior = RecoveryCode(parsing: card), try await store?.matchesRecovery(prior.fingerprint) == true
            else { throw LockIssue.invalidKey }
            code = prior
        } else { code = RecoveryCode() }
        let next: LockCredential
        if replacing, let credential {
            next = try credential.changingRecovery(to: code, master: master)
        } else {
            next = try await Task.detached(priority: .userInitiated) {
                try LockCredential(password: password, kind: kind, recovery: code, master: master)
            }.value
        }
        try validate(ticket)
        if reuse {
            try await install(next, master: master, ticket: ticket)
            return nil
        }
        let challenge = RecoveryCard(code)
        pending = (next, code.groups[challenge.challenge], master)
        return challenge
    }

    // Confirm a newly generated card or explicitly adopt a verified backup on a new phone.
    func registerBackupKey(_ fingerprint: Data, replacing: Bool = false) async throws {
        guard !busy, !enabled, status == .open, let store, !registered || replacing else { throw LockIssue.expired }
        busy = true
        defer { busy = false }
        let ticket = revision
        try validate(ticket)
        try await store.registerRecovery(fingerprint, replacing: replacing)
        registered = true
        try validate(ticket)
    }

    func backupKey(_ input: String) async throws -> RecoveryCode {
        guard !busy, status == .open else { throw LockIssue.expired }
        guard let code = RecoveryCode(parsing: input) else { throw LockIssue.invalidKey }
        busy = true
        defer { busy = false }
        let ticket = revision
        try validate(ticket)
        if let credential {
            guard let master = try credential.master(recovery: code.compact),
                  master == (try access.read()) else { throw LockIssue.invalidKey }
            // A pre-1.9 credential has no fingerprint. Remember only the verifier on first use.
            if credential.recoveryFingerprint == nil, !registered, let store {
                try await store.registerRecovery(code.fingerprint)
                registered = true
            }
        } else {
            guard registered, try await store?.matchesRecovery(code.fingerprint) == true else {
                throw LockIssue.invalidKey
            }
        }
        try validate(ticket)
        return code
    }

    func cancelConversion() {
        if conversion?.isCancellable == true { conversion?.cancel() }
    }

    func discardChallenge() {
        pending = nil
    }

    func confirm(_ answer: String) async throws {
        guard !busy, let pending, awaySince == nil else { throw LockIssue.expired }
        guard RecoveryCode.normalized(answer) == pending.answer else { throw LockIssue.wrongGroup }
        busy = true
        defer { busy = false }
        try await install(pending.credential, master: pending.master, ticket: revision)
    }

    private func install(_ next: LockCredential, master: SymmetricKey, ticket: Int) async throws {
        let enabling = !enabled
        defer { conversion = nil }
        // Persist the wrapped key first. After an interruption we can open
        // either the untouched original or the already converted library.
        try await storage.set(next)
        credential = next
        if enabling {
            do {
                try validate(ticket)
                let progress = Progress(totalUnitCount: -1)
                conversion = progress
                try await store?.protect(with: master, progress: progress)
            } catch LibraryProtection.Failure.committed {
                lockNow(notice: LibraryProtection.Failure.committed.localizedDescription)
                throw LibraryProtection.Failure.committed
            } catch {
                do {
                    try await storage.set(nil)
                    credential = nil
                    access.activate(nil)
                    try await store?.resume()
                    open()
                } catch { lockNow(notice: "请重新解锁以检查应用锁状态。"); throw error }
                throw error
            }
        }
        // A rolled-back first setup may retry the same card until this view
        // closes or the app is interrupted. Both paths discard the challenge.
        self.pending = nil
        try await resume(master, ticket: ticket)
    }

    func disable(password: String) async throws {
        guard !busy, enabled, status == .open else { throw LockIssue.expired }
        busy = true
        defer { busy = false }
        let ticket = revision
        _ = try await require(.password(password))
        try validate(ticket)
        do {
            if let store {
                if let fingerprint = credential?.recoveryFingerprint {
                    try await store.registerRecovery(fingerprint, replacing: true)
                    registered = true
                    try validate(ticket)
                }
                let progress = Progress(totalUnitCount: -1)
                conversion = progress
                defer { conversion = nil }
                try await store.removeProtection(progress: progress) { [storage] in try await storage.set(nil) }
            } else {
                try await storage.set(nil)
            }
        } catch LibraryProtection.Failure.committed {
            lockNow(notice: LibraryProtection.Failure.committed.localizedDescription)
            throw LibraryProtection.Failure.committed
        } catch {
            if access.locked { lockNow(notice: "应用锁未关闭，请重新解锁。") }
            throw error
        }
        credential = nil
        access.activate(nil)
        invalidate()
        try await store?.resume()
        open()
    }
}
