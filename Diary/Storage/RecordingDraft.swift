import AVFAudio
import Foundation

/// A recorder owns one protected staging directory. The tiny receipt is
/// written before recording starts. Only the final database save retires it.
struct RecordingDraft: Sendable {
    private static let prefix = ".record-"
    let folder: URL
    private let initial: Receipt
    private let audio: FileFrames.MediaWriter
    private let info: FileFrames.MediaWriter
    private let encrypted: Bool

    var input: URL { folder.appending(path: "Input.m4a") }
    var began: Date { initial.began }

    struct Receipt: Codable, Sendable {
        let day: Day
        let began: Date
        let offset: Int
        let passage: UUID
        var file: MediaFile

        // A live editor keeps its insertion point. After process death the
        // last saved text wins, including any seal. Recover only the sound.
        @discardableResult func append(to entry: inout JournalEntry) throws -> Bool {
            guard day == entry.day else { throw JournalFailure.invalid }
            guard !entry.media.contains(where: { $0.id == file.id }) else { return false }
            let part = Passage(id: passage, beganAt: began, modifiedAt: began, offsetSeconds: offset,
                               blocks: [DiaryBlock(kind: .audio, assets: [file])])
            if entry.sealedAt == nil {
                entry.passages.append(part)
                entry.passages.sort(by: Passage.chronological)
            } else {
                entry.late.append(part)
                entry.late.sort(by: Passage.chronological)
            }
            try entry.validate()
            return true
        }

        func save(using writer: FileFrames.MediaWriter, replacing: Bool = false) throws {
            let bytes = try JSONEncoder().encode(self)
            guard bytes.count <= 65_536 else { throw JournalFailure.invalid }
            try writer.write(size: UInt64(bytes.count), replacing: replacing, durable: replacing) { _ in bytes }
        }
    }

    init(store: JournalStore, day: Day, began: Date = .now, zone: TimeZone = .current) throws {
        let key = try store.media.session.read()
        try store.writing?.prepare()
        let file = MediaFile(name: "录音.m4a")
        let root = store.media.directory.deletingLastPathComponent()
        var directory = root.appending(path: Self.prefix + file.id.uuidString, directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.protectionKey: FileProtectionType.complete])
        do {
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try directory.setResourceValues(flags)
            folder = directory
            encrypted = key != nil
            initial = Receipt(day: day, began: began, offset: zone.secondsFromGMT(for: began),
                              passage: UUID(), file: file)
            audio = FileFrames.MediaWriter(target: directory.appending(path: file.fileName), key: key)
            let metadata = directory.appending(path: file.id.uuidString + ".info")
            info = FileFrames.MediaWriter(target: metadata, key: key)
            try initial.save(using: FileFrames.MediaWriter(target: metadata, key: key))
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    func file(duration: TimeInterval, waveform: [Float] = []) -> MediaFile {
        var file = initial.file
        file.duration = duration
        file.waveform = waveform
        return file
    }

    func discard() { try? FileManager.default.removeItem(at: folder) }

    @concurrent func commit(_ file: MediaFile, to vault: MediaVault) async throws {
        try Task.checkCancellation()
        guard file.id == initial.file.id, file.name == initial.file.name, file.duration >= 0.1,
              vault.directory.deletingLastPathComponent().standardizedFileURL.path ==
                folder.deletingLastPathComponent().standardizedFileURL.path else { throw JournalFailure.invalid }
        vault.beginWriteActivity()
        defer { vault.endWriteActivity() }
        let fm = FileManager.default
        let proof: AttachmentProof
        if !fm.fileExists(atPath: audio.target.path) {
            var receipt = initial
            receipt.file = file
            try receipt.save(using: info, replacing: true)
            proof = try Self.stage(input, using: audio, encrypted: encrypted)
        } else {
            proof = try MediaVault(directory: folder, session: vault.session).proof(file.fileName)
        }
        // No live access is needed above. A locked diary leaves the sealed
        // frames here until the next unlock. Authenticate with the live key
        // before moving anything to Media, including on an in-process retry.
        _ = try Self.read(folder, id: file.id, session: vault.session)
        try Self.publish(audio.target, file: file, to: vault)
        vault.rememberWrite(proof)
    }

    private static func stage(_ raw: URL, using writer: FileFrames.MediaWriter, encrypted: Bool) throws -> AttachmentProof {
        let fm = FileManager.default
        guard try FileFrames.regularSize(raw) > 0 else { throw JournalFailure.invalid }
        let source = MediaVault(directory: raw.deletingLastPathComponent())
        let name = writer.target.lastPathComponent
        if encrypted {
            let proof = try source.withOriginal(raw.lastPathComponent) { size, read in
                try writer.write(size: size, read: read)
            }
            try fm.removeItem(at: raw)
            return AttachmentProof(fileName: name, size: proof.size, digest: proof.digest)
        } else {
            try fm.moveItem(at: raw, to: writer.target)
            return try source.proof(name)
        }
    }

    private static func publish(_ staged: URL, file: MediaFile, to vault: MediaVault) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: vault.directory, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.complete])
        guard try fm.attributesOfItem(atPath: vault.directory.path)[.type] as? FileAttributeType == .typeDirectory,
              try FileFrames.regularSize(staged) > 0 else { throw JournalFailure.invalid }
        try Task.checkCancellation()
        _ = try vault.session.read()
        try fm.moveItem(at: staged, to: vault.url(for: file))
    }

    static func pending(in library: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: nil)
            .filter { id(of: $0) != nil }
    }

    private static func id(of folder: URL) -> UUID? {
        let name = folder.lastPathComponent
        guard name.hasPrefix(prefix), let id = UUID(uuidString: String(name.dropFirst(prefix.count))),
              name == prefix + id.uuidString else { return nil }
        return id
    }

    private static func read(_ folder: URL, id: UUID, session: VaultSession) throws -> Receipt {
        var bytes = Data()
        let info = folder.appending(path: id.uuidString + ".info")
        try MediaVault(directory: folder, session: session).withInput(info) { size, read in
            guard size > 0, size <= 65_536 else { throw JournalFailure.invalid }
            bytes = try read(Int(size))
        }
        let result = try JSONDecoder().decode(Receipt.self, from: bytes)
        guard result.file.id == id, result.file.name == "录音.m4a", result.passage != id,
              (-64800...64800).contains(result.offset), result.file.duration >= 0,
              result.file.width >= 0, result.file.height >= 0 else { throw JournalFailure.invalid }
        return result
    }

    // A fragment has no playable attachment or reliable duration. Keep it in
    // the main vault, even for a locked visit whose own key will be retired.
    // The non-UUID stem excludes it from normal attachment collection, while
    // lock changes still migrate it like any other file.
    private static func keepFragment(_ file: URL, id: UUID, in vault: MediaVault,
                                     from reader: MediaVault? = nil, suffix: String = ".m4a") throws {
        let destination = vault.directory.appending(path: "Interrupted-" + id.uuidString + suffix)
        let source = reader ?? MediaVault(directory: file.deletingLastPathComponent())
        let fm = FileManager.default
        try Task.checkCancellation()
        let key = try vault.session.read()
        if !fm.fileExists(atPath: destination.path) {
            if key == nil && reader == nil && file.lastPathComponent == "Input.m4a" {
                _ = try FileFrames.regularSize(file)
                try fm.createDirectory(at: vault.directory, withIntermediateDirectories: true,
                                       attributes: [.protectionKey: FileProtectionType.complete])
                try vault.checkDirectory()
                try fm.moveItem(at: file, to: destination)
                return
            }
            try source.withInput(file) { size, read in
                try vault.write(destination, size: size, read: read)
            }
        }
        // Also makes a retry after publication idempotent. An inaccessible
        // source, a collision or a failed write must leave the receipt pending.
        guard try vault.digest(destination) == source.digest(file) else { throw JournalFailure.invalid }
    }

    static func recover(_ folder: URL, to media: MediaVault, keepingFragmentsIn vault: MediaVault,
                        interrupted: inout Bool) throws -> Receipt? {
        let fm = FileManager.default
        guard let id = id(of: folder),
              try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw JournalFailure.invalid }
        let raw = folder.appending(path: "Input.m4a")
        let staged = folder.appending(path: id.uuidString + ".m4a")
        let target = media.directory.appending(path: staged.lastPathComponent)
        let names = try fm.contentsOfDirectory(atPath: folder.path)
        let expected = [raw.lastPathComponent, staged.lastPathComponent, id.uuidString + ".info"]
        let fragments = names.filter { !expected.contains($0) }
        guard fragments.allSatisfy({ name in
            name.hasPrefix(".") && name.hasSuffix(".partial") &&
                UUID(uuidString: String(name.dropFirst().dropLast(".partial".count))) != nil
        }) else { throw JournalFailure.invalid }
        let hasRaw = names.contains(raw.lastPathComponent)
        let hasStage = names.contains(staged.lastPathComponent)
        let published = try !media.isMissing(staged.lastPathComponent)
        if !hasRaw && !hasStage && !published && !names.contains(id.uuidString + ".info") { return nil }
        let info = folder.appending(path: id.uuidString + ".info")
        var receipt: Receipt
        do {
            guard names.contains(info.lastPathComponent) else { throw JournalFailure.invalid }
            receipt = try read(folder, id: id, session: media.session)
            guard receipt.file.duration > 0 || (!hasStage && !published) else { throw JournalFailure.invalid }
        } catch JournalFailure.invalid, is DecodingError {
            // A broken receipt cannot authorize a date, passage or attachment.
            // Preserve its exact bytes separately. Staged/published audio must
            // still authenticate with the original session before relocation.
            if names.contains(info.lastPathComponent) {
                try keepFragment(info, id: id, in: vault, suffix: ".info")
            }
            if hasStage {
                let source = MediaVault(directory: folder, session: media.session)
                try keepFragment(staged, id: id, in: vault, from: source)
            }
            if published { try keepFragment(target, id: id, in: vault, from: media) }
            if hasRaw { try keepFragment(raw, id: id, in: vault) }
            interrupted = true
            return nil
        }
        // Do not hold a half-written encrypted copy alongside the source
        // while retrying a large recording on a nearly full device.
        if hasRaw, !hasStage, !published {
            for name in fragments {
                let interrupted = folder.appending(path: name)
                _ = try FileFrames.regularSize(interrupted)
                try fm.removeItem(at: interrupted)
            }
        }
        if receipt.file.duration == 0 {
            // A kill between AVAudioRecorder.stop() and the final receipt
            // can leave a valid container. Never guess a broken file's length.
            guard hasRaw, try FileFrames.regularSize(raw) > 0 else { return nil }
            let duration: TimeInterval
            do {
                let sound = try AVAudioFile(forReading: raw)
                duration = Double(sound.length) / sound.fileFormat.sampleRate
                guard duration.isFinite, duration > 0 else { throw JournalFailure.invalid }
            } catch {
                try keepFragment(raw, id: id, in: vault)
                interrupted = true
                return nil
            }
            guard duration >= 0.1 else { return nil }
            receipt.file.duration = duration
            try receipt.save(using: FileFrames.MediaWriter(target: info, key: media.session.read()), replacing: true)
        }
        if !published {
            if !hasStage {
                // The final receipt is durable before staging begins. A recorder
                // which never produced any bytes cannot be retried on launch.
                guard hasRaw, try FileFrames.regularSize(raw) > 0 else {
                    let source = MediaVault(directory: folder, session: media.session)
                    try keepFragment(info, id: id, in: vault, from: source, suffix: ".info")
                    interrupted = true
                    return nil
                }
                let key = try media.session.read()
                _ = try stage(raw, using: FileFrames.MediaWriter(target: staged, key: key), encrypted: key != nil)
            }
            try publish(staged, file: receipt.file, to: media)
        }
        // Only recovery needs a verification pass. A crash may have happened
        // just after publication, before the database or its receipt committed.
        media.rememberWrite(try media.proof(receipt.file.fileName))
        return receipt
    }
}
