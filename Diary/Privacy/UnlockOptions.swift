import CryptoKit
import Foundation
import LocalAuthentication
import Security

protocol FaceKeyStore: Actor {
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

actor DeviceFaceKeys: FaceKeyStore {
    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Diary") + ".quick-face",
         kSecAttrAccount as String: id.uuidString]
    }

    func add(_ key: SymmetricKey, for id: UUID) throws {
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           .biometryCurrentSet, nil) else { throw LockIssue.faceUnavailable }
        var item = query(id)
        item[kSecAttrAccessControl as String] = access
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw LockIssue.faceUnavailable }
    }

    func read(_ id: UUID) throws -> SymmetricKey {
        let context = LAContext()
        defer { context.invalidate() }
        context.localizedFallbackTitle = ""
        context.localizedReason = "回看日记"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error),
              context.hasDiaryBiometry else {
            throw PrivacyLock.faceError(error, fallback: .faceUnavailable)
        }
        var request = query(id)
        request[kSecReturnData as String] = true
        request[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        // This single read is the biometric challenge. No second evaluatePolicy call.
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecUserCanceled { throw CancellationError() }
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
    var hasDiaryBiometry: Bool { biometryType == .faceID || biometryType == .touchID }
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
