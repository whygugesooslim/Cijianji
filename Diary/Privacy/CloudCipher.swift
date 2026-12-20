import CloudKit
import CryptoKit
import Foundation
import Security

/// Own uploaded ciphertext through CKDatabase completion. Keep a fetched
/// CKAsset alive while consuming its URL, without making another media copy.
final class CloudAsset: Sendable {
    let url: URL
    private let temporary: TransferFile?
    private let source: CKAsset?

    init() throws {
        let item = try TransferFile(name: "Ciphertext")
        try Data().write(to: item.file, options: [.withoutOverwriting, .completeFileProtection])
        url = item.file
        temporary = item
        source = nil
    }

    init(_ source: CKAsset) throws {
        guard let file = source.fileURL else { throw CloudVault.Failure.invalidObject }
        url = file
        temporary = nil
        self.source = source
    }

    deinit { temporary?.discard() }
}

enum CloudPayload: Sendable {
    case inline(Data)
    case asset(CloudAsset)

    static let inlineLimit = 128 * 1024

    // Only journal JSON and the account verifier are single envelopes.
    // Attachment paths always use FileFrames, including short recordings.
    func body() throws -> Data {
        switch self {
        case let .inline(data): return data
        case let .asset(asset):
            return try withExtendedLifetime(asset) { try Data(contentsOf: asset.url, options: .mappedIfSafe) }
        }
    }
}

struct AttachmentProof: Codable, Equatable, Sendable {
    let fileName: String
    let size: UInt64
    let digest: Data
}

struct CloudSnapshot: Codable, Equatable, Sendable {
    let entry: JournalEntry
    let proofs: [String: AttachmentProof]

    func validate(legacy: Bool) throws {
        try entry.validate()
        var unique = [UUID: MediaFile]()
        for file in entry.media {
            if let prior = unique[file.id], prior != file { throw JournalFailure.invalid }
            unique[file.id] = file
            if !legacy {
                guard let proof = proofs[file.id.uuidString], proof.digest.count == 32,
                      proof.fileName == file.fileName else { throw JournalFailure.invalid }
            }
        }
        guard proofs.count == (legacy ? 0 : unique.count) else { throw JournalFailure.invalid }
    }
}

struct CloudCipher: Sendable {
    static let verifierID = "pair-v2"
    private static let header = Data("DIARYSYNC".utf8) + [2]
    let account: String
    private let secret: SymmetricKey
    private let key: SymmetricKey

    init(account: String, secret: SymmetricKey = SymmetricKey(size: .bits256)) {
        self.account = account
        self.secret = secret
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: Data(account.utf8),
                                      info: Self.header, outputByteCount: 32)
    }

    init(account: String, recovery: String) throws {
        let code = RecoveryCode.normalized(recovery)
        guard code.utf8.count == 64, code.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw CloudVault.Failure.invalidSecret
        }
        var data = Data()
        var cursor = code.startIndex
        while cursor < code.endIndex {
            let end = code.index(cursor, offsetBy: 2)
            guard let byte = UInt8(code[cursor..<end], radix: 16) else { throw CloudVault.Failure.invalidSecret }
            data.append(byte)
            cursor = end
        }
        self.init(account: account, secret: SymmetricKey(data: data))
    }

    var groups: [String] {
        secret.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count, by: 4).map { i in
                raw[i..<(i + 4)].map { String(format: "%02X", $0) }.joined()
            }
        }
    }

    fileprivate var deviceSecret: Data { secret.withUnsafeBytes { Data($0) } }

    func seal(_ bytes: Data, id: String) throws -> Data {
        let box = try AES.GCM.seal(bytes, using: key, authenticating: Self.header + Data(id.utf8))
        guard let combined = box.combined else { throw CloudVault.Failure.invalidObject }
        return Self.header + combined
    }

    func open(_ data: Data, id: String) throws -> Data {
        guard data.starts(with: Self.header) else { throw CloudVault.Failure.invalidObject }
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(Self.header.count))
            return try AES.GCM.open(box, using: key, authenticating: Self.header + Data(id.utf8))
        } catch { throw CloudVault.Failure.invalidObject }
    }

    func verifier() throws -> Data { try seal(Self.header, id: Self.verifierID) }

    func confirm(_ verifier: Data) throws {
        guard (try? open(verifier, id: Self.verifierID)) == Self.header else {
            throw CloudVault.Failure.invalidSecret
        }
    }

    func snapshot(_ item: CloudSnapshot, id: String) throws -> CloudPayload {
        try item.validate(legacy: false)
        let body = try JSONEncoder().encode(item)
        let encrypted = try seal(body, id: id)
        if body.count <= CloudPayload.inlineLimit { return .inline(encrypted) }
        let asset = try CloudAsset()
        try encrypted.write(to: asset.url, options: .completeFileProtection)
        return .asset(asset)
    }

    @concurrent func encrypt(_ file: MediaFile, from media: MediaVault) async throws -> (CloudPayload, AttachmentProof) {
        let asset = try CloudAsset()
        let output = try FileHandle(forWritingTo: asset.url)
        defer { try? output.close() }
        let frames = try FileFrames.media(output, name: file.fileName, key: key, writing: true)
        var length: UInt64 = 0
        var hash = SHA256()
        try media.withInput(media.url(for: file)) { size, read in
            length = size
            try frames.write(FileFrames.word(size))
            try FileFrames.chunks(size) { count in
                let piece = try read(count)
                hash.update(data: piece)
                try frames.write(piece)
            }
        }
        try output.close()
        return (.asset(asset), AttachmentProof(fileName: file.fileName, size: length, digest: Data(hash.finalize())))
    }

    /// A nil destination is a read-back check. Only V1 imports lack a
    /// previously authenticated digest, and that branch is never used to write V1.
    @concurrent func receive(_ payload: CloudPayload, file: MediaFile, proof: AttachmentProof?,
                             legacy: Bool, into media: MediaVault?) async throws {
        guard case let .asset(asset) = payload, (legacy && proof == nil) || proof?.fileName == file.fileName else {
            throw CloudVault.Failure.invalidObject
        }
        defer { withExtendedLifetime(asset) {} }
        let input = try FileHandle(forReadingFrom: asset.url)
        defer { try? input.close() }
        do {
            let frames = try FileFrames.media(input, name: file.fileName, key: legacy ? nil : key, writing: false)
            let size = try frames.mediaSize(stored: FileFrames.regularSize(asset.url))
            guard proof == nil || proof?.size == size else { throw CloudVault.Failure.invalidObject }
            var hash = SHA256()
            func read(_ count: Int) throws -> Data {
                let piece = try frames.read(count)
                hash.update(data: piece)
                return piece
            }
            func validate() throws {
                guard try FileFrames.atEnd(input), proof == nil || Data(hash.finalize()) == proof?.digest else {
                    throw CloudVault.Failure.invalidObject
                }
            }
            if let media {
                try media.write(media.url(for: file), size: size, validate: validate, read: read)
            } else {
                try FileFrames.chunks(size) { _ = try read($0) }
                try validate()
            }
        } catch is BackupCipher.Failure { throw CloudVault.Failure.invalidObject }
    }
}

/// Per-container account identifiers have already been hashed by CloudVault.
/// Neither a diary export nor a local app-lock credential contains this key.
protocol CloudSecrets: Actor {
    func load(_ account: String) throws -> CloudCipher?
    func save(_ cipher: CloudCipher) throws
}

actor CloudKeychain: CloudSecrets {
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Diary") + ".sync.v2",
         kSecAttrAccount as String: account]
    }

    func load(_ account: String) throws -> CloudCipher? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, data.count == 32 else { throw LockIssue.unavailable }
        return CloudCipher(account: account, secret: SymmetricKey(data: data))
    }

    func save(_ cipher: CloudCipher) throws {
        let request = query(cipher.account)
        let values: [String: Any] = [kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                     kSecValueData as String: cipher.deviceSecret]
        let result = SecItemUpdate(request as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound {
            let item = request.merging(values) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw LockIssue.unavailable }
        } else if result != errSecSuccess { throw LockIssue.unavailable }
    }
}
