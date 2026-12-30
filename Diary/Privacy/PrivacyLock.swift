import CryptoKit
import DiaryDomain
import Foundation
import LocalAuthentication
import Observation
import Security

extension LockIssue: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .unavailable: "暂时无法读取钥匙串，请解锁设备后重试。"
        case .faceUnavailable: "请先在系统设置中启用\(DiaryBiometry.name)，并允许「\(DiaryApp.displayName)」使用。"
        case .quickPermission: "当前版本没有使用快捷解锁所需的钥匙串权限，请使用日记密码。"
        case .quickSaveFailed: "未能保存快捷解锁凭据，请稍后重试。"
        case .faceChanged: "请先用日记密码解锁，再到应用锁设置中重新授权\(DiaryBiometry.name)。"
        case .ownerFailed: "请通过设备验证后再试。"
        case .faceLocked: "\(DiaryBiometry.name) 暂时锁定，请用设备密码解锁设备后重试。"
        case .faceFailed: "\(DiaryBiometry.name) 验证未通过，请重试。"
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

private extension CredentialStorage {
    // Authentication can suspend while another instance changes this record.
    // Read and replace on the same actor, with no suspension between them.
    func replace(_ prior: LockCredential?, with value: LockCredential?) throws {
        guard try load() == prior else { throw LockIssue.expired }
        try set(value)
    }
}

actor DeviceCredentials: CredentialStorage {
    static func checkDeletion(_ status: OSStatus) throws {
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LockIssue.unavailable }
    }

    private var query: [String: Any] {
        var account = "local-v1"
        #if DEBUG && targetEnvironment(simulator)
        if case let .interface(id) = DiaryMain.launch {
            account = id.uuidString
        }
        #endif
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Diary") + ".applock",
                kSecAttrAccount as String: account]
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

// The system save panel can outlive the authorization and the key entry fields.
// Only a newly confirmed key has a verifier to register after delivery.
struct BackupDelivery {
    let accessID: UUID
    let fingerprint: Data?
    let replacing: Bool

    @MainActor
    func isCurrent(for lock: PrivacyLock, revision: Int) -> Bool {
        lock.revision == revision && lock.status == .open && !lock.inBackground && lock.access.openID == accessID
    }

    @MainActor
    func saved(using lock: PrivacyLock, revision: Int) async -> String? {
        guard isCurrent(for: lock, revision: revision) else { return nil }
        if let fingerprint {
            do { try await lock.registerBackupKey(fingerprint, replacing: replacing) }
            catch {
                guard isCurrent(for: lock, revision: revision) else { return nil }
                return "备份已保存，本机未能登记新密钥。请保管好这份备份所用的新密钥。"
            }
        }
        return isCurrent(for: lock, revision: revision) ? "加密备份已保存。" : nil
    }
}

enum LockProof: Sendable {
    case firstSetup
    case password(String)
    case recovery(String)
}

// The lock owns authentication. Only its current presentation knows which
// pages are mounted or how to prepare them before removing the cover.
@MainActor protocol LockPresentation: AnyObject {
    func concealForLock()
    func commitBeforeReview() async throws
    func restoreSkyHistory() async
    func prepareReview(_ target: PrivacyLock.Review, validate: () throws -> Void) async throws -> Bool
}

@MainActor @Observable
final class PrivacyLock {
    enum Status { case starting, unavailable, locked, open }
    enum Review: Equatable {
        case overview, search, random, settings, entry(Day, passage: UUID? = nil), latest
    }
    private(set) var review: Review?
    @ObservationIgnored weak var capture: (any LockPresentation)?
    @ObservationIgnored weak var notebook: (any LockPresentation)?

    func requestReview(_ target: Review) {
        guard status == .locked, !busy, review == nil, !concealed else { return }
        review = target
    }

    func cancelReview() {
        guard !busy, status == .locked else { return }
        review = nil
    }

    func takeReview() -> Review? {
        guard status == .open else { return nil }
        defer { review = nil }
        return review
    }
    private(set) var status: Status = .starting
    private(set) var mounted = false
    private(set) var lockCycle = 0
    private var recovered = false
    var options: LockOptions { credential?.policy ?? LockOptions() }
    var writingKey: Data? { status == .locked ? credential?.writingKey : nil }
    var unlockMethods: UnlockMethods {
        UnlockMethods(biometry: (try? LAContext().checkDiaryBiometry()) != nil,
                      quickAccess: faceKeys.accessIssue == nil)
    }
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
    private var awaySince: ContinuousClock.Instant?
    var inBackground: Bool { awaySince != nil }
    @ObservationIgnored let access = VaultSession()
    @ObservationIgnored var libraryURL: URL?
    @ObservationIgnored weak var store: JournalStore? {
        didSet {
            if oldValue !== store { backupRegistration?.cancel() }
            registered = store?.hadRecoveryKey == true
        }
    }
    @ObservationIgnored private var backupRegistration: Task<Void, Error>?
    private var registered = false
    var hasRecoveryKey: Bool { enabled || registered }
    @ObservationIgnored private var pending: (credential: LockCredential, answer: String, master: SymmetricKey)?
    @ObservationIgnored private let storage: any CredentialStorage
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let elapsed: @MainActor () -> TimeInterval
    @ObservationIgnored private let verifyFace: @MainActor () async throws -> Bool

    @ObservationIgnored private let verifyOwner: @MainActor () async throws -> Bool
    @ObservationIgnored private let faceKeys: any FaceKeyStore

    init(now: @escaping @MainActor () -> Date = { .now },
         elapsed: @escaping @MainActor () -> TimeInterval = {
             Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
         },
         storage: any CredentialStorage = DeviceCredentials(),
         faceKeys: any FaceKeyStore = DeviceFaceKeys(),
         verifyFace: @escaping @MainActor () async throws -> Bool = PrivacyLock.faceID,
         verifyOwner: @escaping @MainActor () async throws -> Bool = PrivacyLock.owner) {
        self.storage = storage
        self.now = now
        self.elapsed = elapsed
        self.verifyFace = verifyFace
        self.verifyOwner = verifyOwner
        self.faceKeys = faceKeys
    }

    private static func owner() async throws -> Bool {
        let context = LAContext()
        defer { context.invalidate() }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "使用恢复密钥打开日记")
        } catch {
            throw faceError(error, fallback: .ownerFailed)
        }
    }

    private static func faceID() async throws -> Bool {
        let face = LAContext()
        defer { face.invalidate() }
        face.localizedFallbackTitle = ""
        try face.checkDiaryBiometry()
        do {
            return try await face.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                 localizedReason: "验证\(DiaryBiometry.short)以保护日记")
        } catch {
            throw faceError(error, fallback: .faceFailed)
        }
    }

    nonisolated static func faceError(_ error: Error?, fallback: LockIssue) -> Error {
        switch (error as? LAError)?.code {
        case .biometryLockout: LockIssue.faceLocked
        case .userCancel, .systemCancel, .appCancel: CancellationError()
        case .biometryNotEnrolled, .biometryNotAvailable: LockIssue.faceUnavailable
        default: fallback
        }
    }

    // A different process can change the lock while this one is at the
    // password prompt. Hold the directory from this check through recovery.
    private func checkCredential() async throws {
        guard try await storage.load() == credential else {
            lockNow()
            status = .unavailable
            throw LockIssue.expired
        }
    }

    func openLibrary(at folder: URL) async throws -> JournalStore {
        let session = access
        let lease = try await Task.detached { try LibraryProtection.claim(folder) }.value
        try await checkCredential()
        return try await Task.detached {
            try JournalStore(folder: folder, access: session, lease: lease)
        }.value
    }

    func beginWriting(at folder: URL, key: Data) async throws -> JournalStore {
        let visit = try await Task.detached { try WritingInbox.begin(beside: folder, publicKey: key) }.value
        do {
            try await checkCredential()
            guard writingKey == key else { throw LockIssue.expired }
            return visit
        } catch {
            await visit.retireWriting()
            throw error
        }
    }

    private func existingLibrary() throws -> DirectoryLease? {
        guard let url = store?.folder ?? libraryURL else { return nil }
        do { return try DirectoryLease(url) }
        catch POSIXError.ENOENT { return nil }
    }

    func start() async {
        guard status == .starting || status == .unavailable, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let lease = try existingLibrary()
            defer { withExtendedLifetime(lease) {} }
            let wasEnabled = enabled
            credential = try await restoredCredential()
            guard options.valid else { throw LockIssue.unavailable }
            if enabled {
                lockNow()
            } else {
                // A committed removal may still be waiting for file protection
                // to lift. The existing store must reopen before presenting it.
                if wasEnabled { access.activate(nil) }
                try await store?.resume(lease: lease)
                open()
            }
        } catch {
            // A locked or corrupt Keychain must never be read as an opt-out.
            status = .unavailable
        }
    }

    func deactivate() { concealed = true }

    #if os(macOS)
    @ObservationIgnored private var verifyingSystem = false
    private var promptDeparture: ContinuousClock.Instant?

    func showsUnlockPanel(submitting ticket: Int?) -> Bool {
        status == .locked && (!concealed || (promptDeparture != nil && ticket == revision))
    }

    // A system challenge can take focus. Keep the first departure in case
    // the user switches apps instead of returning from the prompt.
    func deferDepartureDuringPrompt(at time: ContinuousClock.Instant) -> Bool {
        guard verifyingSystem else { return false }
        if promptDeparture == nil { promptDeparture = time }
        return true
    }
    #endif

    private func systemCheck<T>(_ check: @MainActor () async throws -> T) async throws -> T {
        #if os(macOS)
        guard !concealed, !Task.isCancelled else { throw LockIssue.expired }
        verifyingSystem = true
        defer {
            verifyingSystem = false
            if let promptDeparture { leave(at: promptDeparture) }
        }
        #endif
        return try await check()
    }

    func leave(at time: ContinuousClock.Instant = .now, protectedData: Bool = true) {
        #if os(macOS)
        promptDeparture = nil
        #endif
        concealed = true
        if awaySince == nil {
            awaySince = time
            invalidate()
        }
        if !protectedData || (enabled && options.minutes == 0) { expireOnce() }
    }

    @ObservationIgnored private var expiredWhileAway = false

    private func expireOnce() {
        guard !expiredWhileAway else { return }
        expiredWhileAway = true
        lockNow()
    }

    // Run before showing the scene and again on activation. Neither a live clock
    // nor a running process is required during the time spent in the background.
    func checkReturn(at time: ContinuousClock.Instant = .now, protectedData: Bool) {
        let expired = awaySince.map { options.expired(after: $0.duration(to: time)) } ?? false
        if !protectedData || (expired && enabled) { expireOnce() }
    }

    func activate(at time: ContinuousClock.Instant = .now, protectedData: Bool) {
        #if os(macOS)
        promptDeparture = nil
        #endif
        checkReturn(at: time, protectedData: protectedData)
        awaySince = nil
        expiredWhileAway = false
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
            review = nil
            lockCycle &+= 1
            recovered = false
            unlockNotice = notice
            status = .locked
            access.lock()
            notebook?.concealForLock()
            #if os(iOS)
            DiaryImages.purgeAll()
            #endif
            for view in visibleMedia.values { view.clear() }
            if let store { Task { await store.closeIfLocked() } }
        }
    }

    private func invalidate() {
        cancelConversion()
        backupRegistration?.cancel()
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

    private func resume(_ master: SymmetricKey, ticket: Int, lease: DirectoryLease? = nil) async throws {
        try validate(ticket)
        let entering = status == .locked
        // No private session exists yet. A full disk must leave the current
        // editor and its unsaved changes available when the user cancels.
        if entering, let capture {
            let cycle = lockCycle
            try await capture.commitBeforeReview()
            do { try validate(ticket) }
            catch {
                // The writing store is closed. A brief absence may have
                // invalidated the ticket without replacing the page.
                if lockCycle == cycle { lockNow() }
                throw error
            }
        }
        do {
            access.activate(master)
            try await store?.resume(lease: lease)
            let replacingPage = entering && review != nil && notebook != nil && store != nil
            if replacingPage, let notebook, let target = review {
                let consumed = try await notebook.prepareReview(target) { try self.validate(ticket) }
                try validate(ticket)
                if consumed { review = nil }
            } else {
                await notebook?.restoreSkyHistory()
            }
            try validate(ticket)
            if status == .locked && mounted && !replacingPage {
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

    // The continuous clock advances through sleep and survives app relaunch.
    // Keep it in the local credential only. An older record has a wall date
    // alone, so translate its remaining wait once, bounded by that retry level.
    private func restoredCredential() async throws -> LockCredential? {
        guard let original = try await storage.load() else { return nil }
        var restored = original
        guard let attempts = restored.attempts, let until = attempts.until else { return restored }
        let limit = LockCredential.Attempts.delay(after: attempts.failures)
        let ticks = elapsed()
        let remaining: TimeInterval
        if let deadline = attempts.deadline {
            guard deadline - ticks > limit else { return restored }
            // The clock restarted. Count time since boot, never wait for the
            // uptime of the previous boot or extend the penalty on relaunch.
            remaining = max(0, limit - ticks)
        } else {
            remaining = min(limit, max(0, until.timeIntervalSince(now())))
        }
        restored.attempts = .init(failures: attempts.failures,
                                  until: remaining > 0 ? now().addingTimeInterval(remaining) : nil,
                                  deadline: remaining > 0 ? ticks + remaining : nil)
        try await storage.replace(original, with: restored)
        return restored
    }

    var retryDeadline: TimeInterval? { credential?.attempts?.deadline }

    var waitSeconds: Int {
        guard let deadline = retryDeadline else { return 0 }
        return Int(max(0, min(300, ceil(deadline - elapsed()))))
    }

    private func noteFailure(_ current: LockCredential) async throws {
        var next = current
        // Persist with the device-only wrapped key. Three failures start the
        // wait at five seconds. Full authentication clears the count.
        let count = min(9, max(0, current.attempts?.failures ?? 0)) + 1
        let delay = LockCredential.Attempts.delay(after: count)
        next.attempts = .init(failures: count, until: delay > 0 ? now().addingTimeInterval(delay) : nil,
                              deadline: delay > 0 ? elapsed() + delay : nil)
        try await storage.replace(current, with: next)
        credential = next
    }

    // No previously successful factor can be reused in a different operation.
    private func require(_ proof: LockProof, setup: UnlockMethod = .both) async throws -> SymmetricKey {
        let ticket = revision
        if case .password = proof, waitSeconds > 0 { throw LockIssue.waiting(waitSeconds) }
        switch proof {
        case .recovery:
            guard try await systemCheck(verifyOwner) else { throw LockIssue.ownerFailed }
        case .firstSetup:
            if setup == .face, let issue = faceKeys.accessIssue { throw issue }
            if setup != .password, try await !systemCheck(verifyFace) { throw LockIssue.faceFailed }
        case .password:
            if options.method == .both && !(status == .open && recovered), try await !systemCheck(verifyFace) {
                throw LockIssue.faceFailed
            }
        }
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
                try await storage.replace(credential, with: next)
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

    func unlock(password: String) async throws { try await authenticate(.password(password)) }

    func unlock(recovery: String) async throws { try await authenticate(.recovery(recovery)) }

    func unlockWithFace() async throws { try await authenticate(nil) }

    private func authenticate(_ proof: LockProof?) async throws {
        guard !busy, status == .locked, let current = credential else { throw LockIssue.expired }
        busy = true
        defer { busy = false }
        let ticket = revision
        let lease = try existingLibrary()
        try await checkCredential()
        try validate(ticket)
        let master: SymmetricKey
        if let proof {
            master = try await require(proof)
        } else {
            guard current.policy.method == .face, let grant = current.faceGrant else { throw LockIssue.faceChanged }
            if let issue = faceKeys.accessIssue { throw issue }
            master = try await systemCheck { try await grant.open(in: faceKeys) }
        }
        try validate(ticket)
        guard var next = credential else { throw LockIssue.expired }
        if next.needsUpgrade || next.writingKey == nil || next.attempts != nil {
            if next.needsUpgrade { next = try next.upgraded(master: master) }
            next.writingKey = try WritingEnvelope.publicKey(master)
            next.attempts = nil
            try await storage.replace(credential, with: next)
            credential = next
        }
        try await resume(master, ticket: ticket, lease: lease)
        if case .recovery = proof { recovered = true }
    }

    func configure(_ settings: LockOptions, password: String, renew: Bool = false) async throws {
        guard !busy, status == .open, enabled, settings.valid else { throw LockIssue.expired }
        let authorizing = settings.method != options.method || renew
        if authorizing, settings.method == .face, let issue = faceKeys.accessIssue { throw issue }
        busy = true
        defer { busy = false }
        let ticket = revision
        let master = try await require(.password(password))
        try validate(ticket)
        guard var next = credential, master == (try access.read()) else { throw LockIssue.expired }
        if settings.method != .password, authorizing,
           (options.method != .both || recovered), try await !systemCheck(verifyFace) { throw LockIssue.faceFailed }
        try validate(ticket)
        next.options = settings
        if settings.method != .face { next.faceGrant = nil }
        try await persist(next, master: master, ticket: ticket, renew: renew)
        recovered = false
    }

    private func persist(_ candidate: LockCredential, master: SymmetricKey, ticket: Int, renew: Bool = false) async throws {
        var next = candidate
        next.writingKey = try WritingEnvelope.publicKey(master)
        let old = credential?.faceGrant?.id
        if next.policy.method == .face && (credential?.policy.method != .face || renew) {
            next.faceGrant = try await FaceGrant.create(master: master, in: faceKeys)
        }
        do {
            try validate(ticket)
            try await storage.replace(credential, with: next)
            credential = next
        } catch {
            if let id = next.faceGrant?.id, id != old { await faceKeys.remove(id) }
            throw error
        }
        if let old, old != next.faceGrant?.id { await faceKeys.remove(old) }
    }

    // A fresh challenge is issued only for a new or explicitly replaced card.
    func prepare(_ proof: LockProof, password: String, kind: PasswordKind,
                 using card: String = "", replacing: Bool = false, settings: LockOptions = LockOptions()) async throws -> RecoveryCard? {
        guard !busy, settings.valid, replacing || kind.accepts(password) else { throw LockIssue.invalidPassword }
        busy = true
        defer { busy = false }
        pending = nil
        let ticket = revision
        let lease = try status == .locked ? existingLibrary() : nil
        if enabled {
            try await checkCredential()
            try validate(ticket)
        }
        let master = try await require(proof, setup: settings.method)
        try validate(ticket)
        if let current = credential, !replacing {
            let next = try await Task.detached(priority: .userInitiated) {
                try current.changingPassword(to: password, kind: kind, master: master)
            }.value
            try validate(ticket)
            try await install(next, master: master, ticket: ticket, lease: lease)
            if case .recovery = proof { recovered = true }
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
        var next: LockCredential
        if replacing, let credential {
            next = try credential.changingRecovery(to: code, master: master)
        } else {
            next = try await Task.detached(priority: .userInitiated) {
                try LockCredential(password: password, kind: kind, recovery: code, master: master)
            }.value
        }
        if !enabled { next.options = settings }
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
        defer { busy = false; backupRegistration = nil }
        let ticket = revision
        try validate(ticket)
        // The store can be busy. Revoke a queued write immediately on lock,
        // before the next SwiftUI update dismisses the originating panel.
        let registration = Task { try await store.registerRecovery(fingerprint, replacing: replacing) }
        backupRegistration = registration
        try await withTaskCancellationHandler {
            try await registration.value
        } onCancel: { registration.cancel() }
        guard self.store === store else { throw LockIssue.expired }
        // A cancellation after the write cannot undo a committed verifier.
        registered = true
        guard ticket == revision else { throw LockIssue.expired }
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

    private func install(_ next: LockCredential, master: SymmetricKey, ticket: Int,
                         lease: DirectoryLease? = nil) async throws {
        let enabling = !enabled
        defer { conversion = nil }
        if enabling, let store {
            let progress = Progress(totalUnitCount: -1)
            conversion = progress
            do {
                try await store.protect(with: master, progress: progress) {
                    try await self.persist(next, master: master, ticket: ticket)
                    try await self.validate(ticket)
                }
            } catch LibraryProtection.Failure.committed {
                lockNow(notice: LibraryProtection.Failure.committed.localizedDescription)
                throw LibraryProtection.Failure.committed
            } catch {
                // Before persistence, failure/cancellation requires no Keychain
                // rollback. Never delete a credential after the directory swap.
                if enabled {
                    do {
                        try await storage.replace(credential, with: nil)
                        try await finishRemoval()
                    } catch {
                        lockNow(notice: "请重新解锁以检查应用锁状态。")
                        // Re-enter through the same authenticated recovery as a restart.
                        self.store = nil
                        notebook = nil
                        mounted = false
                        throw error
                    }
                }
                throw error
            }
        } else {
            try await persist(next, master: master, ticket: ticket)
        }
        // A rolled-back first setup may retry the same card until this view
        // closes or the app is interrupted. Both paths discard the challenge.
        self.pending = nil
        try await resume(master, ticket: ticket, lease: lease)
    }

    // Recovery is offered only after authenticating an interrupted enable.
    // Process any locked visits with their original key before retiring it.
    func resolveInterruptedEnable(in folder: URL, encrypt: Bool) async throws -> String? {
        guard status == .open, !busy, enabled, store == nil, let master = try access.read() else {
            throw LockIssue.expired
        }
        busy = true
        defer { conversion = nil; busy = false }
        let ticket = revision
        let progress = Progress(totalUnitCount: -1)
        conversion = progress
        let source = VaultSession(authorizedBy: access)
        let lease = try DirectoryLease(folder)
        try await checkCredential()
        try validate(ticket)
        let original = try await Task.detached(priority: .userInitiated) {
            try LibraryProtection.checkInterruptedEnable(folder)
            return try JournalStore(folder: folder, access: source, lease: lease)
        }.value
        defer { source.lock() }
        try validate(ticket)
        let notice = try await original.receiveWriting(unlockingWith: encrypt ? nil : master)
        try validate(ticket)
        if progress.isCancelled { throw CancellationError() }
        if encrypt {
            try await original.protect(with: master, progress: progress, continuing: true) {
                try await self.checkCredential()
                try await self.validate(ticket)
            }
        } else {
            // A malformed recording receipt in the original can remain there,
            // but no encrypted visit may lose its only key.
            try lease.reserve()
            defer { withExtendedLifetime(lease) {} }
            try await checkCredential()
            guard try WritingInbox.pending(folder).isEmpty else { throw JournalFailure.storage(JournalStore.pendingNotice) }
            if let fingerprint = credential?.recoveryFingerprint {
                try await original.registerRecovery(fingerprint, replacing: true)
            }
            try validate(ticket)
            try LibraryProtection.checkInterruptedEnable(folder)
            progress.isCancellable = false
            if progress.isCancelled { throw CancellationError() }
            try await storage.replace(credential, with: nil)
            try await finishRemoval()
        }
        return notice
    }

    func disable(password: String) async throws {
        guard !busy, enabled, status == .open else { throw LockIssue.expired }
        busy = true
        defer { busy = false }
        let ticket = revision
        try await checkCredential()
        _ = try await require(.password(password))
        try validate(ticket)
        do {
            if let store {
                let fingerprint = credential?.recoveryFingerprint
                let progress = Progress(totalUnitCount: -1)
                conversion = progress
                defer { conversion = nil }
                try await store.removeProtection(progress: progress, recovery: fingerprint) { [storage, credential] in
                    try await storage.replace(credential, with: nil)
                }
                if fingerprint != nil { registered = true }
            } else {
                try await storage.replace(credential, with: nil)
            }
        } catch LibraryProtection.Failure.committed {
            lockNow(notice: LibraryProtection.Failure.committed.localizedDescription)
            throw LibraryProtection.Failure.committed
        } catch {
            if access.locked { lockNow(notice: "应用锁未关闭，请重新解锁。") }
            throw error
        }
        invalidate()
        try await finishRemoval()
    }

    // Keychain deletion has committed. Publish the new policy before any
    // suspension, even if a lock arrived during the database swap.
    private func finishRemoval() async throws {
        let retired = credential?.faceGrant?.id
        credential = nil
        access.activate(nil)
        if status == .locked { status = .starting }
        if let retired { await faceKeys.remove(retired) }
        do {
            try await store?.resume()
            await notebook?.restoreSkyHistory()
            open()
        } catch {
            mounted = false
            status = .unavailable
            throw error
        }
    }
}
