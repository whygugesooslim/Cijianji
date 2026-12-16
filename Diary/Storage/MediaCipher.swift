import CryptoKit
import Foundation

/// Shared by .diary archives and local attachments. Each attachment starts with a
/// version, a fresh salt and the authenticated byte count, followed by 1 MiB frames.
final class FileFrames {
    static let chunk = 1 << 20
    private static let overhead = 28 // CryptoKit's 12-byte nonce and 16-byte tag
    private static let invalid = BackupCipher.Failure.invalidData
    private static let magic = Data("DIARYMD".utf8) + [1]

    static func media(_ file: FileHandle, name: String, key: SymmetricKey?, writing: Bool) throws -> FileFrames {
        guard let key else { return FileFrames(file: file, key: nil, header: Data()) }
        let salt: Data
        if writing {
            salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
            try file.write(contentsOf: magic + salt)
        } else {
            guard try exactly(magic.count, from: file) == magic else { throw invalid }
            salt = try exactly(16, from: file)
        }
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: salt,
                                             info: magic + Data(name.utf8), outputByteCount: 32)
        return FileFrames(file: file, key: derived, header: magic + salt)
    }

    func mediaSize(stored: UInt64) throws -> UInt64 {
        guard key != nil else { return stored }
        let size = try Self.number(read(8))
        let count = size == 0 ? 0 : (size - 1) / UInt64(Self.chunk) + 1
        guard size <= stored, try stored - size == file.offset() + count * UInt64(Self.overhead)
        else { throw JournalFailure.invalid }
        return size
    }

    static func regularSize(_ url: URL) throws -> UInt64 {
        guard url.isFileURL else { throw invalid }
        let info = try FileManager.default.attributesOfItem(atPath: url.path)
        guard info[.type] as? FileAttributeType == .typeRegular, let length = info[.size] as? NSNumber
        else { throw invalid }
        return length.uint64Value
    }

    static func chunks(_ length: UInt64, _ body: (Int) throws -> Void) throws {
        var remaining = length
        while remaining > 0 {
            let n = min(remaining, UInt64(chunk))
            try autoreleasepool { try body(Int(n)) }
            remaining -= n
        }
    }

    static func exactly(_ count: Int, from handle: FileHandle) throws -> Data {
        var result = Data()
        while result.count < count {
            guard let next = try handle.read(upToCount: count - result.count), !next.isEmpty else { throw invalid }
            result.append(next)
        }
        return result
    }

    static func atEnd(_ input: FileHandle) throws -> Bool {
        try input.read(upToCount: 1)?.isEmpty ?? true
    }

    static func word(_ value: UInt64) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    static func number(_ data: Data) -> UInt64 {
        data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }
    }

    private let file: FileHandle
    private let key: SymmetricKey?
    private let binding: Data
    private var sequence: UInt64 = 0

    init(file: FileHandle, key: SymmetricKey?, header: Data) {
        self.file = file
        self.key = key
        binding = Data(SHA256.hash(data: header))
    }

    func write(_ plain: Data) throws {
        try Task.checkCancellation()
        guard let key else { return try file.write(contentsOf: plain) }
        let box = try AES.GCM.seal(plain, using: key, authenticating: binding + Self.word(sequence))
        guard let bytes = box.combined else { throw Self.invalid }
        try file.write(contentsOf: bytes)
        sequence += 1
    }

    func read(_ count: Int) throws -> Data {
        try Task.checkCancellation()
        guard let key else { return try Self.exactly(count, from: file) }
        let bytes = try Self.exactly(count + Self.overhead, from: file)
        do {
            let box = try AES.GCM.SealedBox(combined: bytes)
            let plain = try AES.GCM.open(box, using: key, authenticating: binding + Self.word(sequence))
            sequence += 1
            return plain
        } catch {
            throw Self.invalid
        }
    }
}
