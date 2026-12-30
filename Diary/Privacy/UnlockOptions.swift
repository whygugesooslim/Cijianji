import CryptoKit
import Foundation
import LocalAuthentication
import Security

protocol FaceKeyStore: Actor {
    nonisolated var accessIssue: LockIssue? { get }
    func add(_ key: SymmetricKey, for id: UUID) throws
    func read(_ id: UUID) throws -> SymmetricKey
    func remove(_ id: UUID) async
}

// Keychain only holds a disposable wrapping key. Replacing the grant in the
// credential invalidates the old path even if cleanup is interrupted.
extension FaceGrant {
    private static func binding(_ id: UUID) -> Data { Data(("diary.face.v1." + id.uuidString).utf8) }

    static func create(master: SymmetricKey, in store: any FaceKeyStore) async throws -> FaceGrant {
        let id = UUID()
        let key = SymmetricKey(size: .bits256)
        let context = binding(id)
        let box = try master.withUnsafeBytes { try AES.GCM.seal($0, using: key, authenticating: context) }
        guard let sealed = box.combined else { throw LockIssue.unavailable }
        try await store.add(key, for: id)
        return FaceGrant(id: id, sealed: sealed)
    }

    func open(in store: any FaceKeyStore) async throws -> SymmetricKey {
        let key = try await store.read(id)
        var raw = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key, authenticating: Self.binding(id))
        defer { raw.resetBytes(in: raw.indices) }
        guard raw.count == 32 else { throw LockIssue.unavailable }
        return SymmetricKey(data: raw)
    }
}

#if os(macOS)
// Only the signed process can tell us whether it has a default access group.
enum MacKeychainAccess {
    case granted, missing, unknown

    private static let groups = "keychain-access-groups"
    private static let appID = "com.apple.application-identifier"
    static let current: Self = {
        guard let task = SecTaskCreateFromSelf(nil) else { return .unknown }
        let values = SecTaskCopyValuesForEntitlements(task, [groups, appID] as CFArray, nil)
        return Self(entitlements: values as? [String: Any])
    }()

    init(entitlements: [String: Any]?) {
        guard let entitlements,
              let groups = (entitlements[Self.groups] ?? [String]()) as? [String],
              groups.allSatisfy({ !$0.isEmpty }),
              let appID = (entitlements[Self.appID] ?? "") as? String,
              entitlements[Self.appID] == nil || !appID.isEmpty else {
            self = .unknown
            return
        }
        self = groups.isEmpty && appID.isEmpty ? .missing : .granted
    }
}
#endif

actor DeviceFaceKeys: FaceKeyStore {
    nonisolated let accessIssue: LockIssue? = {
        #if os(macOS)
        switch MacKeychainAccess.current {
        case .granted: nil
        case .missing: .quickPermission
        case .unknown: .unavailable
        }
        #else
        nil
        #endif
    }()

    private func query(_ id: UUID) -> [String: Any] {
        var item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Diary") + ".quick-face",
            kSecAttrAccount as String: id.uuidString
        ]
        #if os(macOS)
        item[kSecUseDataProtectionKeychain as String] = true
        #endif
        return item
    }

    func add(_ key: SymmetricKey, for id: UUID) throws {
        #if os(macOS)
        if let accessIssue { throw accessIssue }
        try LAContext().checkDiaryBiometry()
        #endif
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           .biometryCurrentSet, nil) else { throw LockIssue.quickSaveFailed }
        var item = query(id)
        item[kSecAttrAccessControl as String] = access
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        switch SecItemAdd(item as CFDictionary, nil) {
        case errSecSuccess: break
        case errSecUserCanceled: throw CancellationError()
        case errSecMissingEntitlement: throw LockIssue.quickPermission
        default: throw LockIssue.quickSaveFailed
        }
    }

    func read(_ id: UUID) throws -> SymmetricKey {
        let context = LAContext()
        defer { context.invalidate() }
        context.localizedFallbackTitle = ""
        context.localizedReason = "回看日记"
        try context.checkDiaryBiometry()
        var request = query(id)
        request[kSecReturnData as String] = true
        request[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        // This single read is the biometric challenge. No second evaluatePolicy call.
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecUserCanceled { throw CancellationError() }
        if status == errSecMissingEntitlement { throw LockIssue.quickPermission }
        if status == errSecItemNotFound { throw LockIssue.faceChanged }
        guard status == errSecSuccess, var data = result as? Data, data.count == 32 else { throw LockIssue.faceFailed }
        defer { data.resetBytes(in: data.indices) }
        return SymmetricKey(data: data)
    }

    func remove(_ id: UUID) {
        SecItemDelete(query(id) as CFDictionary)
    }
}

extension LAContext {
    func checkDiaryBiometry() throws {
        var error: NSError?
        guard canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error),
              biometryType == .faceID || biometryType == .touchID else {
            throw PrivacyLock.faceError(error, fallback: .faceUnavailable)
        }
    }
}

enum DiaryBiometry {
    static let touch: Bool = {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType == .touchID
    }()
    static let short = touch ? "指纹" : "面容"
    static let name = touch ? "触控 ID" : "面容 ID"
}

struct UnlockMethods {
    let biometry: Bool
    let quickAccess: Bool

    var suggested: UnlockMethod { biometry && quickAccess ? .face : .password }

    func allows(_ method: UnlockMethod) -> Bool {
        #if os(macOS)
        switch method {
        case .password: true
        case .face: suggested == .face
        case .both: biometry
        }
        #else
        true
        #endif
    }

    func choices(keeping current: UnlockMethod?) -> [UnlockMethod] {
        UnlockMethod.allCases.filter { $0 == current || allows($0) }
    }
}

extension UnlockMethod {
    var title: String {
        switch self {
        case .password: "日记密码"
        case .face: DiaryBiometry.name
        case .both: "\(DiaryBiometry.short)与密码"
        }
    }

    var detail: String {
        switch self {
        case .password: "用独立的日记密码回看。"
        case .face: "用\(DiaryBiometry.name) 回看，也可以用日记密码。"
        case .both: "回看时需要\(DiaryBiometry.name) 和日记密码。"
        }
    }
}
