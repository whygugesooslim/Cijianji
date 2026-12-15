import Foundation
import LocalAuthentication
import Observation
import Security

enum LockIssue: LocalizedError {
    case unavailable, faceUnavailable, faceFailed, invalidPassword, invalidKey, wrongGroup, expired

    var errorDescription: String? {
        switch self {
        case .unavailable: "暂时无法读取钥匙串，请解锁 iPhone 后重试。"
        case .faceUnavailable: "请先在 iPhone 设置中启用面容 ID，并允许「\(DiaryApp.displayName)」使用。"
        case .faceFailed: "面容 ID 验证未通过，请重试。"
        case .invalidPassword: "日记密码有误。"
        case .invalidKey: "恢复密钥有误。"
        case .wrongGroup: "请核对这一组字符。"
        case .expired: "请重新验证。"
        }
    }
}

protocol CredentialStorage: Actor {
    func load() throws -> LockCredential?
    func set(_ credential: LockCredential?) throws
}

private actor DeviceCredentials: CredentialStorage {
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
            guard SecItemDelete(query as CFDictionary) == errSecSuccess else { throw LockIssue.unavailable }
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
    private(set) var revision = 0

    private var credential: LockCredential?
    var settingUp = false
    var enabled: Bool { credential != nil }
    var kind: PasswordKind { credential?.kind ?? .sixDigits }
    var covered: Bool { status != .open || ((enabled || settingUp) && concealed) }

    @ObservationIgnored private var awaySince: ContinuousClock.Instant?
    @ObservationIgnored private var pending: (credential: LockCredential, answer: String)?
    @ObservationIgnored private let storage: any CredentialStorage
    @ObservationIgnored private let verifyFace: @MainActor () async throws -> Bool

    init(storage: any CredentialStorage = DeviceCredentials(),
         verifyFace: @escaping @MainActor () async throws -> Bool = PrivacyLock.faceID) {
        self.storage = storage
        self.verifyFace = verifyFace
    }

    private static func faceID() async throws -> Bool {
        let face = LAContext()
        defer { face.invalidate() }
        face.localizedFallbackTitle = ""
        let policy = LAPolicy.deviceOwnerAuthenticationWithBiometrics
        guard face.canEvaluatePolicy(policy, error: nil), face.biometryType == .faceID else {
            throw LockIssue.faceUnavailable
        }
        return (try? await face.evaluatePolicy(policy, localizedReason: "验证面容与独立日记密码")) == true
    }

    func start() async {
        guard status == .starting || status == .unavailable, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            credential = try await storage.load()
            if enabled { status = .locked } else { open() }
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

    func lockNow() {
        invalidate()
        if enabled { status = .locked }
    }

    private func invalidate() {
        revision += 1
        pending = nil
    }

    private func open() {
        status = .open
        mounted = true
    }

    private func validate(_ ticket: Int) throws {
        guard ticket == revision, awaySince == nil, !Task.isCancelled else { throw LockIssue.expired }
    }

    // No previously successful factor can be reused in a different operation.
    private func require(_ proof: LockProof) async throws {
        guard try await verifyFace() else { throw LockIssue.faceFailed }
        switch (credential, proof) {
        case (nil, .firstSetup) where status == .open:
            return
        case let (credential?, .password(value)):
            let verified = try await Task.detached(priority: .userInitiated) {
                try credential.accepts(password: value)
            }.value
            if !verified { throw LockIssue.invalidPassword }
        case let (credential?, .recovery(value)):
            if !credential.accepts(recovery: value) { throw LockIssue.invalidKey }
        default:
            throw LockIssue.expired
        }
    }

    func unlock(password: String) async throws {
        guard !busy, status == .locked else { throw LockIssue.expired }
        busy = true
        defer { busy = false }
        let ticket = revision
        try await require(.password(password))
        try validate(ticket)
        open()
    }

    func prepare(_ proof: LockProof, password: String, kind: PasswordKind) async throws -> RecoveryCard {
        guard !busy, kind.accepts(password) else { throw LockIssue.invalidPassword }
        busy = true
        defer { busy = false }
        pending = nil
        let ticket = revision
        try await require(proof)
        try validate(ticket)
        let code = RecoveryCode()
        let next = try await Task.detached(priority: .userInitiated) {
            try LockCredential(password: password, kind: kind, recovery: code)
        }.value
        try validate(ticket)
        let group = Int.random(in: code.groups.indices)
        pending = (next, code.groups[group])
        return RecoveryCard(groups: code.groups, challenge: group)
    }

    func discardChallenge() {
        pending = nil
    }

    func confirm(_ answer: String) async throws {
        guard !busy, let pending, awaySince == nil else { throw LockIssue.expired }
        guard RecoveryCode.normalized(answer) == pending.answer else { throw LockIssue.wrongGroup }
        busy = true
        defer { busy = false }
        let ticket = revision
        try await storage.set(pending.credential)
        credential = pending.credential
        self.pending = nil
        if revision == ticket { open() } else { lockNow() }
    }

    func disable(password: String) async throws {
        guard !busy, enabled, status == .open else { throw LockIssue.expired }
        busy = true
        defer { busy = false }
        let ticket = revision
        try await require(.password(password))
        try validate(ticket)
        try await storage.set(nil)
        credential = nil
        invalidate()
        open()
    }
}
