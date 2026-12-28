import DiaryDomain
import Foundation
import OSLog

/// Only fixed labels cross the logging boundary. No error description, file name, identifier or user input.
enum LibraryLog: String {
    case database, protection, backup, restore

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Diary", category: "Library")

    static func category(_ error: Error) -> String? {
        switch error {
        case is CancellationError, JournalFailure.busy, CocoaError.userCancelled: nil
        case LibraryProtection.Failure.full, LibraryProtection.Failure.space,
             CocoaError.fileWriteOutOfSpace, POSIXError.ENOSPC: "space"
        case LibraryProtection.Failure.committed: "reopen"
        case JournalFailure.unavailableMedia, BackupSourceIssue.original: "media"
        case is BackupCipher.Failure: "archive"
        case is DecodingError, JournalFailure.invalid, BackupSourceIssue.entry: "invalid"
        case is LockIssue: "credential"
        case is CocoaError, is POSIXError: "file"
        default: "storage"
        }
    }

    func recordFailure<T>(_ operation: () throws -> T) rethrows -> T {
        do { return try operation() }
        catch {
            if let code = Self.category(error) {
                Self.log.error("\(self.rawValue, privacy: .public) \(code, privacy: .public)")
            }
            throw error
        }
    }
}
