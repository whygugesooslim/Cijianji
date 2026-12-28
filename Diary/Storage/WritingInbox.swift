import CryptoKit
import DiaryDomain
import Foundation

/// One visit can edit its own text and media, never list or open earlier visits.
/// Only the live editor uses a transient SQLite connection. On disk there is
/// one small authenticated snapshot and the originals, never a second library.
struct WritingInbox: Sendable {
    let library: URL
    let folder: URL
    private let envelope: WritingEnvelope
    private let libraryLease: DirectoryLease?
    private let visit: DirectoryLease

    static func root(_ library: URL) -> URL {
        library.deletingLastPathComponent().appending(path: ".\(library.lastPathComponent).writing", directoryHint: .isDirectory)
    }

    static func begin(beside library: URL, publicKey: Data) throws -> JournalStore {
        if FileManager.default.fileExists(atPath: root(library).path) { try checkDirectory(root(library)) }
        let id = UUID()
        let key = SymmetricKey(size: .bits256)
        let envelope = try WritingEnvelope(key: key, to: publicKey, id: id)
        let folder = root(library).appending(path: id.uuidString, directoryHint: .isDirectory)
        let libraryLease: DirectoryLease?
        do { libraryLease = try DirectoryLease(library) }
        catch POSIXError.ENOENT { libraryLease = nil }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        let inbox = try Self(library: library, folder: folder, envelope: envelope,
                             libraryLease: libraryLease, visit: DirectoryLease(folder))
        return try JournalStore(folder: folder, access: VaultSession(key), writing: inbox)
    }

    fileprivate func retire() {
        visit.release()
        libraryLease?.release()
    }

    private static let name = "Passages"
    private static let header = "Envelope"

    func prepare() throws {
        let fm = FileManager.default
        let key = folder.appending(path: Self.header)
        if !fm.fileExists(atPath: key.path) {
            try JSONEncoder().encode(envelope).write(to: key, options: [.atomic, .completeFileProtection])
        }
    }

    func save(_ entry: JournalEntry, session: VaultSession) throws {
        guard try session.read() != nil else { throw JournalFailure.invalid }
        try prepare()
        // No deletions, seals or revision history can travel from a locked editor.
        let snapshot = JournalEntry(day: entry.day, passages: entry.passages)
        let bytes = try JSONEncoder().encode(snapshot)
        var offset = 0
        try MediaVault(directory: folder, session: session).write(
            folder.appending(path: Self.name), size: UInt64(bytes.count), replacing: true
        ) { length in
            defer { offset += length }
            return bytes[offset..<(offset + length)]
        }
    }

    func discardIfEmpty() {
        let fm = FileManager.default
        // Inaccessible protected data is not evidence that a visit was empty.
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path),
              !names.contains(Self.name), (try? RecordingDraft.pending(in: folder).isEmpty) == true else { return }
        try? fm.removeItem(at: folder)
    }

    static func pending(_ library: URL) throws -> [URL] {
        let root = root(library)
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        try checkDirectory(root)
        return try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { item in
            guard UUID(uuidString: item.lastPathComponent)?.uuidString == item.lastPathComponent else { return false }
            // Keep unreadable visits pending. Each is checked independently
            // during merge, so it cannot hold back unrelated valid entries.
            do {
                try checkDirectory(item)
                if fm.fileExists(atPath: item.appending(path: name).path) { return true }
                return try !RecordingDraft.pending(in: item).isEmpty
            } catch { return true }
        }
    }

    private static func checkDirectory(_ url: URL) throws {
        guard try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw JournalFailure.invalid }
    }

    static func merge(_ folder: URL, db: JournalDatabase, media: MediaVault, master: SymmetricKey,
                      interrupted: inout Bool) throws {
        let visit = try DirectoryLease(folder, exclusive: true)
        defer { withExtendedLifetime(visit) {} }
        guard let id = UUID(uuidString: folder.lastPathComponent) else {
            throw JournalFailure.invalid
        }
        let receipt = "writing." + id.uuidString
        let fm = FileManager.default
        if try db.metadata(receipt, as: Bool.self) != true {
            let keyFile = folder.appending(path: header)
            guard try FileFrames.regularSize(keyFile) <= 4096 else { throw JournalFailure.invalid }
            let envelope = try JSONDecoder().decode(WritingEnvelope.self, from: Data(contentsOf: keyFile))
            let access = VaultSession(try envelope.open(with: master, id: id))
            defer { access.lock() }
            let source = MediaVault(directory: folder, session: access)
            let snapshot = folder.appending(path: name)
            var draft: JournalEntry?
            if fm.fileExists(atPath: snapshot.path) {
                var data = Data()
                try source.withInput(snapshot) { size, read in
                    try FileFrames.chunks(size) { length in
                        try db.checkAccess()
                        data.append(try read(length))
                    }
                }
                let new = try JSONDecoder().decode(JournalEntry.self, from: data)
                guard new.sealedAt == nil, new.late.isEmpty, new.fixedIDs == nil, new.fixedAt == nil,
                      new.fixedLateAt == nil, new.unsealedLate == nil, new.removals.isEmpty,
                      new.restored == nil else { throw JournalFailure.invalid }
                draft = new
            }
            let originals = folder.appending(path: "Media")
            if fm.fileExists(atPath: originals.path) { try checkDirectory(originals) }
            let local = MediaVault(directory: originals, session: access)
            for item in try RecordingDraft.pending(in: folder) {
                try db.checkAccess()
                let recording = try DirectoryLease(item, exclusive: true)
                defer { withExtendedLifetime(recording) {} }
                guard let clip = try RecordingDraft.recover(item, to: local, keepingFragmentsIn: media,
                                                            interrupted: &interrupted, canPublish: { file, _ in
                    draft?.media.contains { $0.id == file.id } != true
                }) else { continue }
                var entry = draft ?? JournalEntry(day: clip.day)
                try clip.append(to: &entry)
                draft = entry
            }
            if let new = draft, !new.isEmpty {
                var files = [UUID: OriginalReference]()
                try OriginalReference.collect(new, in: &files)
                let lease = try files.isEmpty ? nil : media.holdOriginals()
                defer { withExtendedLifetime(lease) {} }
                var proofs = [AttachmentProof]()
                for file in files.values {
                    try Task.checkCancellation()
                    try db.checkAccess()
                    let to = media.directory.appending(path: file.name)
                    // An interruption may leave one fully published but unreferenced original.
                    if fm.fileExists(atPath: to.path) {
                        let proof = try local.proof(file.name)
                        guard try media.proof(file.name) == proof else { throw JournalFailure.invalid }
                        proofs.append(proof)
                    } else {
                        let proof = try local.withOriginal(file.name) { count, read in
                            try media.write(to, size: count, read: read)
                        }
                        proofs.append(proof)
                    }
                }
                // Another connection can edit or seal the day during the copy.
                // On failure the source and any fully published files are reusable.
                try db.transaction {
                    guard try db.metadata(receipt, as: Bool.self) != true else { return }
                    var entry = try db.entry(new.day) ?? JournalEntry(day: new.day)
                    let prior = Set((entry.passages + entry.late).map(\.id)).union(entry.removals.keys)
                    guard prior.isDisjoint(with: new.passages.map(\.id)) else { throw JournalFailure.invalid }
                    entry.appendUnsealed(new.passages)
                    try entry.validate()
                    try db.put(entry, originals: proofs)
                    try db.setMetadata(receipt, true)
                }
            }
        }
        // Never discard a source before the main transaction commits. The receipt
        // also prevents an old snapshot from resurrecting an edited/deleted entry.
        try fm.removeItem(at: folder)
        _ = try? db.query("DELETE FROM meta WHERE key=?", key: receipt)
    }
}

extension JournalStore {
    static let pendingNotice = "部分新落笔尚未合入，原件已保留。重新打开时会再试。"
    static let interruptedNotice = "有录音未能完整恢复，相关文件已单独保留在本机。"

    func receiveWriting(unlockingWith recovery: SymmetricKey? = nil) throws -> String? {
        guard writing == nil else { return nil }
        let pending: [URL], recordings: [URL]
        let master = try media.session.read() ?? recovery
        do {
            pending = try master == nil ? [] : WritingInbox.pending(folder)
            recordings = try RecordingDraft.pending(in: folder)
        } catch { return Self.pendingNotice }
        guard !pending.isEmpty || !recordings.isEmpty else { return nil }
        guard canMaintainLibrary, !synchronizing else { return Self.pendingNotice }
        var success = true, interrupted = false
        for item in recordings {
            try Task.checkCancellation()
            try db.checkAccess()
            do {
                let recording = try DirectoryLease(item, exclusive: true)
                defer { withExtendedLifetime(recording) {} }
                if let clip = try RecordingDraft.recover(item, to: media, keepingFragmentsIn: media,
                                                         interrupted: &interrupted, canPublish: { file, proof in
                    if let expected = try db.originalProof(file.fileName) { return expected == proof }
                    return try db.mediaReferences(readUnindexed: true)?.contains(file.fileName) == false &&
                        db.stagedMediaIDs()?.contains(file.id.uuidString) == false
                }) {
                    let proofs = try db.transaction {
                        var entry = try db.entry(clip.day) ?? JournalEntry(day: clip.day)
                        let added = try clip.append(to: &entry)
                        let originals = media.pendingProofs(for: entry)
                        if added { try db.put(entry, originals: originals) }
                        else { for proof in originals { try db.rememberOriginal(proof) } }
                        return originals
                    }
                    media.committed(proofs)
                }
                try FileManager.default.removeItem(at: item)
            } catch is CancellationError { throw CancellationError() }
            catch { success = false }
        }
        for item in pending {
            guard let master else { throw JournalFailure.invalid }
            try Task.checkCancellation()
            try db.checkAccess()
            do {
                try autoreleasepool {
                    try WritingInbox.merge(item, db: db, media: media, master: master, interrupted: &interrupted)
                }
            }
            catch is CancellationError { throw CancellationError() }
            catch { success = false }
        }
        guard success else { return Self.pendingNotice }
        return interrupted ? Self.interruptedNotice : nil
    }

    func requireMergedWriting() throws {
        guard try WritingInbox.pending(folder).isEmpty, try RecordingDraft.pending(in: folder).isEmpty
        else { throw JournalFailure.storage(Self.pendingNotice) }
    }

    func retireWriting() {
        guard let writing else { return }
        db.close()
        media.session.lock()
        if !media.hasActiveWrites { writing.discardIfEmpty() }
        writing.retire()
    }
}
