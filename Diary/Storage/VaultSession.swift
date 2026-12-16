import CryptoKit
import Synchronization

// An open, unprotected library has a nil key. A locked library must never
// fall back to opening that same path as plaintext.
final class VaultSession: Sendable {
    private enum State: Sendable {
        case open(SymmetricKey?)
        case locked
    }

    private let state: Mutex<State>

    init(_ key: SymmetricKey? = nil) {
        state = Mutex(.open(key))
    }

    func read() throws -> SymmetricKey? {
        try state.withLock {
            guard case let .open(key) = $0 else { throw JournalFailure.storage("请先解锁此间集。") }
            return key
        }
    }

    func activate(_ key: SymmetricKey?) { state.withLock { $0 = .open(key) } }
    func changeIfOpen(_ key: SymmetricKey?) {
        state.withLock { if case .open = $0 { $0 = .open(key) } }
    }

    func lock() { state.withLock { $0 = .locked } }

    var locked: Bool {
        state.withLock {
            if case .locked = $0 { return true }
            return false
        }
    }
}
