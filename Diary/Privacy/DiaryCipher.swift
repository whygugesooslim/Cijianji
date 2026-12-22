import CommonCrypto
import CryptoKit
import Foundation

enum LockIssue: Error, Equatable {
    case unavailable, faceUnavailable, faceLocked, faceFailed, invalidPassword, invalidKey, wrongGroup, expired
    case waiting(Int), faceChanged, ownerFailed
}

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
            case .invalidPassword: "请填写恢复密钥或旧备份密码。"
            case .derivation: "这次未能加密，请重试。"
            case .unsupported: "无法识别这份备份的格式或版本。"
            case .invalidData: "密钥或原密码有误，或备份已损坏。"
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

    var guidance: String {
        switch self {
        case .sixDigits: "六位数字便于输入，使用较长的混合密码更安全。"
        case .digits: "请设置至少六位数字。"
        case .phrase: "请设置至少八个字符，可以包含汉字、字母、数字和符号。"
        }
    }

    func accepts(_ value: String) -> Bool {
        acceptsExisting(value) && value.count >= (self == .phrase ? 8 : 6)
    }

    // Old custom passwords did not have a minimum length.
    func acceptsExisting(_ value: String) -> Bool {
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

    var compact: String { groups.joined() }

    // Only this verifier, never the card, may survive in an unprotected library.
    var fingerprint: Data { Data(SHA256.hash(data: Data(("diary.recovery.card.v1." + compact).utf8))) }

    init?(parsing value: String) {
        let bytes = Array(Self.normalized(value).utf8)
        guard bytes.count == 32, bytes.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else { return nil }
        groups = stride(from: 0, to: 32, by: 4).map { String(decoding: bytes[$0..<($0 + 4)], as: UTF8.self) }
    }

    static func normalized(_ value: String) -> String {
        value.uppercased().filter { !$0.isWhitespace && $0 != "-" }
    }
}

enum UnlockMethod: String, Codable, CaseIterable, Sendable {
    case password, face, both

    var title: String {
        switch self {
        case .password: "日记密码"
        case .face: "面容 ID"
        case .both: "面容与密码"
        }
    }

    var detail: String {
        switch self {
        case .password: "用独立的日记密码回看。"
        case .face: "用面容 ID 回看，也可以用日记密码。"
        case .both: "回看时需要面容 ID 和日记密码。"
        }
    }
}

// Absent on earlier credentials. Never infer a weaker mode from hardware availability.
struct LockOptions: Codable, Equatable, Sendable {
    var method: UnlockMethod = .both
    // nil lasts until process exit or loss of protected data.
    var minutes: Int? = 1

    var valid: Bool { minutes.map { (0...1440).contains($0) } ?? true }

    var delayTitle: String {
        switch minutes {
        case nil: "仅重新启动时"
        case 0: "立即"
        case let value?: "\(value) 分钟"
        }
    }

    func expired(after duration: Duration) -> Bool {
        guard valid else { return true }
        return minutes.map { duration >= .seconds(60 * $0) } ?? false
    }
}

struct FaceGrant: Codable, Sendable {
    let id: UUID
    let sealed: Data
}

// Version 1 stored two HMACs. Version 2 keeps only the master key sealed separately under each HMAC.
struct LockCredential: Codable, Sendable {
    private(set) var kind: PasswordKind
    struct Attempts: Codable, Sendable {
        let failures: Int
        let until: Date? // For readers predating the continuous deadline.
        var deadline: TimeInterval?

        static func delay(after count: Int) -> TimeInterval {
            count < 3 ? 0 : Double(min(300, 5 << (min(9, count) - 3)))
        }
    }
    var attempts: Attempts?
    var options: LockOptions?
    var faceGrant: FaceGrant?
    var writingKey: Data?
    var policy: LockOptions { options ?? LockOptions() }
    private let version: UInt8?
    private var salt: Data
    private var passwordTag: Data
    private var recoveryTag: Data
    // Version 2 bound both envelopes to the original salt and kind. Retain that
    // context for the recovery envelope when rotating only the daily password.
    private struct Binding: Codable, Sendable {
        let kind: PasswordKind
        let salt: Data
    }
    private var recoveryBinding: Binding?
    private(set) var recoveryFingerprint: Data?
    private static let context = Data("diary.lock.password.v1".utf8)
    private static let recoveryContext = Data("diary.lock.recovery.v1".utf8)

    init(password: String, kind: PasswordKind, recovery: RecoveryCode,
         master: SymmetricKey = SymmetricKey(size: .bits256)) throws {
        guard kind.accepts(password) else { throw BackupCipher.Failure.invalidPassword }
        let salt = PasswordKey.salt()
        let key = try PasswordKey.derive(password, salt: salt)
        let secret = SymmetricKey(data: Data(recovery.groups.joined().utf8))
        try self.init(kind: kind, salt: salt, master: master,
                      password: Data(HMAC<SHA256>.authenticationCode(for: Self.context, using: key)),
                      recovery: Data(HMAC<SHA256>.authenticationCode(for: Self.recoveryContext + salt, using: secret)))
        recoveryFingerprint = recovery.fingerprint
    }

    private static func header(_ kind: PasswordKind, _ salt: Data) -> Data {
        Data("diary.lock.master.v2.\(kind.rawValue)".utf8) + salt
    }

    private init(kind: PasswordKind, salt: Data, master: SymmetricKey, password: Data, recovery: Data) throws {
        guard master.bitCount == 256 else { throw BackupCipher.Failure.invalidData }
        self.kind = kind
        self.salt = salt
        version = 2
        passwordTag = try Self.wrap(master, password, Self.context, kind, salt)
        recoveryTag = try Self.wrap(master, recovery, Self.recoveryContext, kind, salt)
    }

    private static func wrap(_ master: SymmetricKey, _ tag: Data, _ context: Data,
                             _ kind: PasswordKind, _ salt: Data) throws -> Data {
        let key = SymmetricKey(data: tag)
        let header = Self.header(kind, salt) + context
        let box = try master.withUnsafeBytes { try AES.GCM.seal($0, using: key, authenticating: header) }
        guard let data = box.combined else { throw BackupCipher.Failure.derivation }
        return data
    }

    func changingRecovery(to code: RecoveryCode, master: SymmetricKey) throws -> Self {
        var next = try needsUpgrade ? upgraded(master: master) : self
        let key = SymmetricKey(data: Data(code.compact.utf8))
        let tag = Data(HMAC<SHA256>.authenticationCode(for: Self.recoveryContext + salt, using: key))
        next.recoveryTag = try Self.wrap(master, tag, Self.recoveryContext, kind, salt)
        next.recoveryBinding = nil
        next.recoveryFingerprint = code.fingerprint
        next.attempts = nil
        return next
    }

    func changingPassword(to value: String, kind: PasswordKind, master: SymmetricKey) throws -> Self {
        guard kind.accepts(value) else { throw BackupCipher.Failure.invalidPassword }
        var next = try needsUpgrade ? upgraded(master: master) : self
        next.recoveryBinding = recoveryBinding ?? Binding(kind: self.kind, salt: salt)
        next.kind = kind
        next.salt = PasswordKey.salt()
        let key = try PasswordKey.derive(value, salt: next.salt)
        let tag = Data(HMAC<SHA256>.authenticationCode(for: Self.context, using: key))
        next.passwordTag = try Self.wrap(master, tag, Self.context, kind, next.salt)
        next.attempts = nil
        return next
    }

    var needsUpgrade: Bool {
        version == nil && salt.count == 16 && passwordTag.count == 32 && recoveryTag.count == 32
    }

    func upgraded(master: SymmetricKey) throws -> LockCredential {
        guard needsUpgrade else { throw BackupCipher.Failure.invalidData }
        return try Self(kind: kind, salt: salt, master: master, password: passwordTag, recovery: recoveryTag)
    }

    func master(password: String) throws -> SymmetricKey? {
        guard kind.acceptsExisting(password) else { return nil }
        return try unwrap(passwordTag, using: PasswordKey.derive(password, salt: salt), context: Self.context)
    }

    func master(recovery value: String) throws -> SymmetricKey? {
        let normalized = RecoveryCode.normalized(value)
        guard normalized.utf8.count == 32 else { return nil }
        let secret = SymmetricKey(data: Data(normalized.utf8))
        return try unwrap(recoveryTag, using: secret, context: Self.recoveryContext)
    }

    private func unwrap(_ stored: Data, using secret: SymmetricKey, context: Data) throws -> SymmetricKey? {
        let binding = context == Self.recoveryContext ? recoveryBinding : nil
        let salt = binding?.salt ?? self.salt
        let kind = binding?.kind ?? self.kind
        let input = context == Self.recoveryContext ? context + salt : context
        if needsUpgrade {
            guard HMAC<SHA256>.isValidAuthenticationCode(stored, authenticating: input, using: secret) else { return nil }
            return SymmetricKey(size: .bits256)
        }
        guard version == 2, salt.count == 16, stored.count == 12 + 32 + 16 else { throw BackupCipher.Failure.invalidData }
        let key = SymmetricKey(data: HMAC<SHA256>.authenticationCode(for: input, using: secret))
        let box = try AES.GCM.SealedBox(combined: stored)
        do {
            var bytes = try AES.GCM.open(box, using: key, authenticating: Self.header(kind, salt) + context)
            defer { bytes.resetBytes(in: bytes.indices) }
            return SymmetricKey(data: bytes)
        } catch CryptoKitError.authenticationFailure { return nil }
    }
}
