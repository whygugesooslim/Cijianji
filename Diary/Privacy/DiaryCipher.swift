import CommonCrypto
import CryptoKit
import Foundation

private enum PasswordKey {
    static func salt() -> Data {
        SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    // Format 1 fixes the work factor. An untrusted file never controls KDF cost.
    static func derive(_ password: String, salt: Data) throws -> SymmetricKey {
        guard !password.isEmpty, salt.count == 16 else { throw BackupCipher.Failure.invalidPassword }
        var bytes = Array(password.precomposedStringWithCanonicalMapping.utf8CString)
        var key = [UInt8](repeating: 0, count: 32)
        defer {
            _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
            _ = key.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
        }
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), bytes, bytes.count - 1, Array(salt), salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &key, key.count
        )
        guard status == kCCSuccess else { throw BackupCipher.Failure.derivation }
        return SymmetricKey(data: key)
    }
}

enum BackupCipher {
    enum Failure: LocalizedError {
        case invalidPassword, derivation, unsupported, invalidData

        var errorDescription: String? {
            switch self {
            case .invalidPassword: "请填写备份密码。"
            case .derivation: "这次未能加密，请重试。"
            case .unsupported: "无法识别这份备份的格式或版本。"
            case .invalidData: "备份密码有误，或文件已损坏。"
            }
        }
    }

    // Header and salt are authenticated too. CryptoKit supplies a fresh 96-bit nonce.
    private static let signature = Data("DIARYBK".utf8) + [1]

    static func seal(_ data: Data, password: String) throws -> Data {
        let salt = PasswordKey.salt()
        let header = signature + salt
        let key = try PasswordKey.derive(password, salt: salt)
        let box = try AES.GCM.seal(data, using: key, authenticating: header)
        guard let encrypted = box.combined else { throw Failure.derivation }
        return header + encrypted
    }

    static func open(_ data: Data, password: String) throws -> Data {
        let headerLength = signature.count + 16
        guard data.count >= headerLength + 12 + 16, data.starts(with: signature) else {
            throw Failure.unsupported
        }
        let header = data.prefix(headerLength)
        let key = try PasswordKey.derive(password, salt: header.suffix(16))
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(headerLength))
            return try AES.GCM.open(box, using: key, authenticating: header)
        } catch {
            throw Failure.invalidData
        }
    }
}

enum PasswordKind: String, Codable, CaseIterable, Sendable {
    case sixDigits, digits, phrase

    var title: String {
        switch self {
        case .sixDigits: "六位数字"
        case .digits: "自定数字"
        case .phrase: "混合密码"
        }
    }

    func accepts(_ value: String) -> Bool {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if self == .phrase { return true }
        return (self == .digits || value.count == 6) && value.utf8.allSatisfy { (48...57).contains($0) }
    }
}

struct RecoveryCode: Sendable {
    let groups: [String]

    init() {
        let hex = PasswordKey.salt().map { String(format: "%02X", $0) }
        groups = stride(from: 0, to: hex.count, by: 2).map { hex[$0] + hex[$0 + 1] }
    }

    static func normalized(_ value: String) -> String {
        value.uppercased().filter { !$0.isWhitespace && $0 != "-" }
    }
}

// Only salted verification tags reach the device-only Keychain.
struct LockCredential: Codable, Sendable {
    let kind: PasswordKind
    private let salt: Data
    private let passwordTag: Data
    private let recoveryTag: Data
    private static let context = Data("diary.lock.password.v1".utf8)
    private static let recoveryContext = Data("diary.lock.recovery.v1".utf8)

    init(password: String, kind: PasswordKind, recovery: RecoveryCode) throws {
        guard kind.accepts(password) else { throw BackupCipher.Failure.invalidPassword }
        self.kind = kind
        salt = PasswordKey.salt()
        let key = try PasswordKey.derive(password, salt: salt)
        passwordTag = Data(HMAC<SHA256>.authenticationCode(for: Self.context, using: key))
        let secret = SymmetricKey(data: Data(recovery.groups.joined().utf8))
        recoveryTag = Data(HMAC<SHA256>.authenticationCode(for: Self.recoveryContext + salt, using: secret))
    }

    func accepts(password: String) throws -> Bool {
        guard kind.accepts(password) else { return false }
        let key = try PasswordKey.derive(password, salt: salt)
        return HMAC<SHA256>.isValidAuthenticationCode(passwordTag, authenticating: Self.context, using: key)
    }

    func accepts(recovery value: String) -> Bool {
        let normalized = RecoveryCode.normalized(value)
        guard normalized.utf8.count == 32 else { return false }
        let secret = SymmetricKey(data: Data(normalized.utf8))
        return HMAC<SHA256>.isValidAuthenticationCode(
            recoveryTag, authenticating: Self.recoveryContext + salt, using: secret
        )
    }
}
