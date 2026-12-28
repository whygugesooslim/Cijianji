import Foundation

/// One lane per library for file coordination, cryptography and print layout.
/// Swift tasks keep their own cancellation state throughout the operation.
actor LibraryIO {
    private let queue = DispatchSerialQueue(label: "Diary.library.transfer", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    func run<T: Sendable>(_ operation: @Sendable () throws -> T) throws -> T {
        try Task.checkCancellation()
        return try operation()
    }

    func barrier() {}
}

/// Created and destroyed on LibraryIO. Never pass the live SQLite connection
/// across actors or keep a read transaction open while rendering a document.
struct TransferLibrary {
    let media: MediaVault
    let db: JournalDatabase

    init(folder: URL, media: MediaVault, access: UUID, writing: Bool, lease: DirectoryLease? = nil) throws {
        let vault = try media.borrowing(access)
        self.media = vault
        db = try JournalDatabase(folder: folder, key: vault.session.read(), role: writing ? .maintenance : .reader,
                                 lease: lease)
        db.access = vault.session
        try db.checkAccess()
    }
}
