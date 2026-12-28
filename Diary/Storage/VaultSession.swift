import CryptoKit
import DiaryDomain
import Foundation
import Synchronization

// An open, unprotected library has a nil key. A locked library must never
// fall back to opening that same path as plaintext.
final class VaultSession: Sendable {
    private enum State: Sendable {
        case open(SymmetricKey?, UUID = UUID())
        case switching
        case locked
    }

    private let state: Mutex<State>

    // A temporary plaintext recovery session must be revoked together with
    // the authenticated session that authorized it.
    private let authorization: VaultSession?
    private let authorizationID: UUID?

    private var revoked: Bool {
        guard let authorization else { return false }
        return authorizationID == nil || authorization.openID != authorizationID
    }

    init(_ key: SymmetricKey? = nil, authorizedBy authorization: VaultSession? = nil) {
        self.authorization = authorization
        authorizationID = authorization?.openID
        state = Mutex(.open(key))
    }

    func read() throws -> SymmetricKey? {
        guard !revoked else { throw JournalFailure.busy }
        return try state.withLock {
            guard case let .open(key, _) = $0 else { throw JournalFailure.storage("请先解锁此间集。") }
            return key
        }
    }

    func freeze() throws {
        try state.withLock {
            guard case .open(nil, _) = $0 else { throw JournalFailure.busy }
            $0 = .switching
        }
    }

    func thaw() {
        state.withLock { if case .switching = $0 { $0 = .open(nil) } }
    }

    func activate(_ key: SymmetricKey?) { state.withLock { $0 = .open(key) } }
    func changeIfOpen(_ key: SymmetricKey?) {
        state.withLock { if case .open = $0 { $0 = .open(key) } }
    }

    func lock() { state.withLock { $0 = .locked } }

    // Reopening even the same library with the same key starts a new lifetime.
    // A delayed read can check it without keeping any key material alive.
    var openID: UUID? {
        if revoked { return nil }
        return state.withLock {
            if case let .open(_, id) = $0 { return id }
            return nil
        }
    }

    var locked: Bool { openID == nil }
}
