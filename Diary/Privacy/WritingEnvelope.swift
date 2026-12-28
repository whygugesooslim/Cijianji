import CryptoKit
import DiaryDomain
import Foundation

// The locked app only knows the recipient's public key. Each visit creates
// a fresh key for its text snapshot and media. The recipient's private key
// is only derived on an authenticated visit.
struct WritingEnvelope: Codable, Sendable {
    private let encapsulation: Data
    private let box: Data

    private static func recipient(_ master: SymmetricKey) throws -> Curve25519.KeyAgreement.PrivateKey {
        let seed = HKDF<SHA256>.deriveKey(inputKeyMaterial: master, info: Data("diary.inbox.recipient.v1".utf8),
                                         outputByteCount: 32)
        return try seed.withUnsafeBytes { try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: $0) }
    }

    static func publicKey(_ master: SymmetricKey) throws -> Data {
        try recipient(master).publicKey.rawRepresentation
    }

    private static func info(_ id: UUID) -> Data { Data(("diary.inbox.v1." + id.uuidString).utf8) }

    init(key: SymmetricKey, to publicKey: Data, id: UUID) throws {
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: .Curve25519_SHA256_ChachaPoly,
                                     info: Self.info(id))
        encapsulation = sender.encapsulatedKey
        box = try key.withUnsafeBytes { try sender.seal($0) }
    }

    func open(with master: SymmetricKey, id: UUID) throws -> SymmetricKey {
        var receiver = try HPKE.Recipient(privateKey: Self.recipient(master),
                                          ciphersuite: .Curve25519_SHA256_ChachaPoly,
                                          info: Self.info(id), encapsulatedKey: encapsulation)
        var bytes = try receiver.open(box)
        defer { bytes.resetBytes(in: bytes.indices) }
        guard bytes.count == 32 else { throw JournalFailure.invalid }
        return SymmetricKey(data: bytes)
    }
}
