import CryptoKit
import DiaryDomain
import Foundation
import Security

/// A private, short-lived copy keeps the provider's URL inside its coordinated read.
final class SyncAsset: Sendable {
    private let temporary: TransferFile
    var url: URL { temporary.file }

    init(copying source: URL? = nil) throws {
        let item = try TransferFile(name: "Ciphertext")
        do {
            if let source {
                try FileManager.default.copyItem(at: source, to: item.file)
            } else {
                try Data().write(to: item.file, options: [.withoutOverwriting, .completeFileProtection])
            }
            temporary = item
        } catch {
            item.discard()
            throw error
        }
    }

    deinit { temporary.discard() }
}

struct SyncSnapshot: Codable, Equatable, Sendable {
    let entry: JournalEntry
    let proofs: [String: AttachmentProof]

    let revision: Int64
    // Only encrypted folder snapshots carry causality. Older readers ignore
    // this member, and old pages with no clocks are still valid.
    var clocks: [UUID: [String: Int64]]?
    var moved: Set<UUID>?

    func validate() throws {
        guard revision > 0 else { throw JournalFailure.invalid }
        try entry.validate()
        if let moved {
            guard clocks != nil, moved.isSubset(of: entry.removals.keys) else { throw JournalFailure.invalid }
        }
        if let clocks {
            let ids = Set((entry.passages + entry.late).map(\.id)).union(entry.removals.keys)
            guard ids == Set(clocks.keys), clocks.values.allSatisfy({ clock in
                !clock.isEmpty && clock.allSatisfy { $0.key.hasPrefix("entry-") && $0.value > 0 }
            }) else { throw JournalFailure.invalid }
        }
        var unique = [UUID: MediaFile]()
        for file in entry.media {
            if let prior = unique[file.id], prior != file { throw JournalFailure.invalid }
            unique[file.id] = file
            guard let proof = proofs[file.id.uuidString], proof.valid(for: file.fileName) else {
                throw JournalFailure.invalid
            }
        }
        guard proofs.count == unique.count else { throw JournalFailure.invalid }
    }
}

struct SyncCipher: Sendable {
    private static let verifierID = "folder-identity"
    static let header = Data("CIJIAN-FOLDER".utf8) + [1]
    let folderID: String
    private let secret: SymmetricKey
    private let key: SymmetricKey

    init(folderID: String, secret: SymmetricKey = SymmetricKey(size: .bits256)) {
        self.folderID = folderID
        self.secret = secret
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: Data(folderID.utf8),
                                      info: Self.header, outputByteCount: 32)
    }

    init(folderID: String, recovery: String) throws {
        let code = RecoveryCode.normalized(recovery)
        guard code.utf8.count == 64, code.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw FolderFailure.invalidSecret
        }
        var data = Data(capacity: 32)
        defer { data.resetBytes(in: data.indices) }
        var cursor = code.startIndex
        while cursor < code.endIndex {
            let end = code.index(cursor, offsetBy: 2)
            guard let byte = UInt8(code[cursor..<end], radix: 16) else { throw FolderFailure.invalidSecret }
            data.append(byte)
            cursor = end
        }
        self.init(folderID: folderID, secret: SymmetricKey(data: data))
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
        guard let combined = box.combined else { throw FolderFailure.invalidObject }
        return Self.header + combined
    }

    func open(_ data: Data, id: String) throws -> Data {
        guard data.starts(with: Self.header) else { throw FolderFailure.invalidObject }
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(Self.header.count))
            return try AES.GCM.open(box, using: key, authenticating: Self.header + Data(id.utf8))
        } catch { throw FolderFailure.invalidObject }
    }

    func verifier() throws -> Data { try seal(Self.header, id: Self.verifierID) }

    func confirm(_ verifier: Data) throws {
        guard (try? open(verifier, id: Self.verifierID)) == Self.header else {
            throw FolderFailure.invalidSecret
        }
    }

    func snapshot(_ item: SyncSnapshot, id: String) throws -> Data {
        try item.validate()
        return try seal(JSONEncoder().encode(item), id: id)
    }

    func readSnapshot(_ data: Data, id: String) throws -> SyncSnapshot {
        let item = try JSONDecoder().decode(SyncSnapshot.self, from: open(data, id: id))
        try item.validate()
        return item
    }

    @concurrent func encrypt(_ file: MediaFile, from media: MediaVault,
                             expected: AttachmentProof? = nil) async throws -> (SyncAsset, AttachmentProof) {
        let asset = try SyncAsset()
        let output = try FileHandle(forWritingTo: asset.url)
        defer { try? output.close() }
        let frames = try FileFrames.media(output, name: file.fileName, key: key, writing: true)
        let proof = try media.withOriginal(file.fileName, expected: expected) { size, read in
            try frames.write(FileFrames.word(size))
            try FileFrames.chunks(size) { try frames.write(read($0)) }
        }
        try output.close()
        return (asset, proof)
    }

    /// A nil destination verifies a previously published file without replacing the local one.
    @concurrent func receive(_ asset: SyncAsset, file: MediaFile, proof: AttachmentProof,
                             into media: MediaVault?) async throws {
        defer { withExtendedLifetime(asset) {} }
        try checkOriginal(at: asset.url, file: file, proof: proof, into: media)
    }

    func checkOriginal(at url: URL, file: MediaFile, proof: AttachmentProof, into media: MediaVault? = nil) throws {
        guard proof.valid(for: file.fileName) else { throw FolderFailure.invalidObject }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        do {
            let frames = try FileFrames.media(input, name: file.fileName, key: key, writing: false)
            let size = try frames.mediaSize(stored: FileFrames.regularSize(url))
            guard proof.size == size else { throw FolderFailure.invalidObject }
            let measurement = AttachmentProof.Measurement()
            func read(_ count: Int) throws -> Data {
                try Task.checkCancellation()
                return try measurement.add(frames.read(count))
            }
            func validate() throws {
                guard try FileFrames.atEnd(input), measurement.proof(file.fileName) == proof else {
                    throw FolderFailure.invalidObject
                }
            }
            if let media {
                try media.write(media.url(for: file), size: size, validate: validate, read: read)
            } else {
                try FileFrames.chunks(size) { _ = try read($0) }
                try validate()
            }
        } catch is BackupCipher.Failure { throw FolderFailure.invalidObject }
    }
}

/// Neither a diary export nor a local app-lock credential contains this key.
protocol SyncSecrets: Actor {
    func load(_ folderID: String) throws -> SyncCipher?
    func save(_ cipher: SyncCipher) throws
    func savedFolders() throws -> Set<String>
    func remove(_ folderID: String) throws
}

actor SyncKeychain: SyncSecrets {
    // Select one store before any item operation. A failed read never changes it.
    private static var useDataProtection: Bool {
        get throws {
            #if os(macOS) && DIARY_MAC_LOCAL_KEYCHAIN
            false
            #elseif os(macOS)
            switch MacKeychainAccess.current {
            case .granted: true
            case .missing: false
            case .unknown: throw FolderFailure.keychainPermissions
            }
            #else
            true
            #endif
        }
    }

    private func query(_ folderID: String? = nil) throws -> [String: Any] {
        var request: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Diary") + ".folder-sync.v1"
        ]
        if try Self.useDataProtection { request[kSecUseDataProtectionKeychain as String] = true }
        request[kSecAttrAccount as String] = folderID
        return request
    }

    func savedFolders() throws -> Set<String> {
        var request = try query()
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw LockIssue.unavailable }
        return Set(items.compactMap { $0[kSecAttrAccount as String] as? String })
    }

    func remove(_ folderID: String) throws {
        let status = SecItemDelete(try query(folderID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LockIssue.unavailable }
    }

    func load(_ folderID: String) throws -> SyncCipher? {
        var request = try query(folderID)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, var data = result as? Data else { throw LockIssue.unavailable }
        result = nil
        defer { data.resetBytes(in: data.indices) }
        guard data.count == 32 else { throw LockIssue.unavailable }
        return SyncCipher(folderID: folderID, secret: SymmetricKey(data: data))
    }

    func save(_ cipher: SyncCipher) throws {
        var bytes = cipher.deviceSecret
        defer { bytes.resetBytes(in: bytes.indices) }
        try save(bytes, for: cipher.folderID)
    }

    private func save(_ bytes: Data, for folderID: String) throws {
        let request = try query(folderID)
        var values: [String: Any] = [kSecValueData as String: bytes]
        if request[kSecUseDataProtectionKeychain as String] != nil {
            values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        let result = SecItemUpdate(request as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound {
            let item = request.merging(values) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw LockIssue.unavailable }
        } else if result != errSecSuccess { throw LockIssue.unavailable }
    }
}
