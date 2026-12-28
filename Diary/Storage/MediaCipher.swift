import CryptoKit
import DiaryDomain
import Darwin
import Foundation
import Synchronization

/// Shared by .diary archives and local attachments. Each attachment starts with a
/// version, a fresh salt and the authenticated byte count, followed by 1 MiB frames.
final class FileFrames {
    static let chunk = 1 << 20
    static let overhead = 28 // CryptoKit's 12-byte nonce and 16-byte tag
    static let headerLength = 60 // magic (8) + salt (16) + length word (8) + tag/nonce (28)
    private static let invalid = BackupCipher.Failure.invalidData
    static let magic = Data("DIARYMD".utf8) + [1]

    static func encryptedSize(_ bytes: UInt64) throws -> UInt64 {
        guard bytes <= UInt64(Int64.max) else { throw invalid }
        let frames = bytes == 0 ? 0 : (bytes - 1) / UInt64(chunk) + 1
        return bytes + UInt64(headerLength) + frames * UInt64(overhead)
    }

    // The recorder can finish just its own file if the diary locks before
    // the background callback. This retains neither the library key nor a
    // way to read other files. The existing on-disk format is unchanged.
    struct MediaWriter: Sendable {
        let target: URL
        private let salt: Data
        private let derived: SymmetricKey?

        init(target: URL, key: SymmetricKey?) {
            self.target = target
            if let key {
                let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
                self.salt = salt
                derived = mediaKey(key, salt: salt, name: target.lastPathComponent)
            } else {
                salt = Data()
                derived = nil
            }
        }

        func write(size: UInt64, replacing: Bool = false, durable: Bool = true, progress: Progress? = nil,
                   validate: () throws -> Void = {}, read: (Int) throws -> Data) throws {
            let directory = target.deletingLastPathComponent()
            let fm = FileManager.default
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.protectionKey: FileProtectionType.complete])
            guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw JournalFailure.invalid }
            let temp = directory.appending(path: ".\(UUID().uuidString).partial")
            try Data().write(to: temp, options: [.withoutOverwriting, .completeFileProtection])
            defer { try? fm.removeItem(at: temp) }
            let output = try FileHandle(forWritingTo: temp)
            defer { try? output.close() }
            let frames = try start(output, derived: derived, salt: salt)
            if derived != nil { try frames.write(word(size)) }
            try chunks(size) { count in
                let data = try read(count)
                guard data.count == count else { throw JournalFailure.invalid }
                try frames.write(data)
                progress?.completedUnitCount += Int64(count)
            }
            // Flush once at publication, never once per chunk. Preserve the
            // previous original if storage reports an error during the flush.
            try Task.checkCancellation()
            if durable { try output.synchronize() }
            try output.close()
            try validate()
            try Task.checkCancellation()
            if replacing, fm.fileExists(atPath: target.path) {
                _ = try regularSize(target)
                _ = try fm.replaceItemAt(target, withItemAt: temp, options: .usingNewMetadataOnly)
            } else {
                try fm.moveItem(at: temp, to: target)
            }
        }
    }

    private static func mediaKey(_ key: SymmetricKey, salt: Data, name: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: salt,
                              info: magic + Data(name.utf8), outputByteCount: 32)
    }

    private static func start(_ file: FileHandle, derived: SymmetricKey?, salt: Data) throws -> FileFrames {
        let header = derived == nil ? Data() : magic + salt
        if !header.isEmpty { try file.write(contentsOf: header) }
        return FileFrames(file: file, key: derived, header: header)
    }

    static func media(_ file: FileHandle, name: String, key: SymmetricKey?, writing: Bool) throws -> FileFrames {
        guard let key else { return FileFrames(file: file, key: nil, header: Data()) }
        if writing {
            let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
            return try start(file, derived: mediaKey(key, salt: salt, name: name), salt: salt)
        }
        guard try exactly(magic.count, from: file) == magic else { throw invalid }
        let salt = try exactly(16, from: file)
        return FileFrames(file: file, key: mediaKey(key, salt: salt, name: name), header: magic + salt)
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
            if next.count == count { return next }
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

    #if DEBUG
    // Limit this test task only, without filling the simulator or its host.
    @TaskLocal static var writeLimit: UInt64?
    #endif

    func write(_ plain: Data) throws {
        try Task.checkCancellation()
        #if DEBUG
        if let limit = Self.writeLimit, try file.offset() + UInt64(plain.count) > limit {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        #endif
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

/// Thread-safe offset reader over DIARYMD v1 1 MiB AES-GCM frames (or plaintext files).
final class MediaSliceReader: @unchecked Sendable {
    let mediaSize: UInt64
    let chunkCount: Int
    private let session: VaultSession
    private let key: SymmetricKey?
    private let derived: SymmetricKey?
    private let binding: Data
    private let state: Mutex<State>

    private struct State {
        var fd: Int32
        var limit: Int
        var cache: [(index: Int, data: Data)] = []

        mutating func trim() {
            while cache.count > limit {
                var evicted = cache.removeFirst()
                Self.wipe(&evicted.data)
            }
        }

        mutating func wipeAll() {
            for i in cache.indices { Self.wipe(&cache[i].data) }
            cache.removeAll()
        }

        private static func wipe(_ data: inout Data) {
            data.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress, raw.count > 0 {
                    _ = memset_s(base, raw.count, 0, raw.count)
                }
            }
        }
    }

    init(url: URL, session: VaultSession, maxCachedChunks: Int = 1) throws {
        let activeKey = try session.read()
        let stored = try Self.regularSize(url)
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw JournalFailure.unavailableMedia }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size >= 0 else {
            Darwin.close(fd)
            throw JournalFailure.invalid
        }
        let actualStored = UInt64(st.st_size)
        guard actualStored == stored else {
            Darwin.close(fd)
            throw JournalFailure.invalid
        }

        self.session = session
        self.key = activeKey
        if let activeKey {
            do {
                guard actualStored >= UInt64(FileFrames.headerLength) else { throw JournalFailure.invalid }
                let head = try Self.preadExact(fd: fd, offset: 0, count: FileFrames.headerLength)
                guard head.prefix(FileFrames.magic.count) == FileFrames.magic else { throw JournalFailure.invalid }
                let salt = head.subdata(in: FileFrames.magic.count..<(FileFrames.magic.count + 16))
                let derivedKey = HKDF<SHA256>.deriveKey(
                    inputKeyMaterial: activeKey, salt: salt,
                    info: FileFrames.magic + Data(url.lastPathComponent.utf8), outputByteCount: 32
                )
                let bind = Data(SHA256.hash(data: FileFrames.magic + salt))
                let box = try AES.GCM.SealedBox(combined: head.suffix(8 + FileFrames.overhead))
                let plainSize = try AES.GCM.open(box, using: derivedKey, authenticating: bind + FileFrames.word(0))
                guard plainSize.count == 8 else { throw JournalFailure.invalid }
                let size = FileFrames.number(plainSize)
                let count = size == 0 ? 0 : (size - 1) / UInt64(FileFrames.chunk) + 1
                guard size <= actualStored,
                      actualStored - size == UInt64(FileFrames.headerLength) + count * UInt64(FileFrames.overhead),
                      count <= UInt64(Int.max) else {
                    throw JournalFailure.invalid
                }
                self.mediaSize = size
                self.chunkCount = Int(count)
                self.derived = derivedKey
                self.binding = bind
            } catch {
                Darwin.close(fd)
                throw (error as? JournalFailure) ?? JournalFailure.invalid
            }
        } else {
            self.mediaSize = actualStored
            self.chunkCount = actualStored == 0 ? 0 : Int((actualStored - 1) / UInt64(FileFrames.chunk) + 1)
            self.derived = nil
            self.binding = Data()
        }
        self.state = Mutex(State(fd: fd, limit: max(1, maxCachedChunks)))
    }

    deinit {
        close()
    }

    var cachedBytes: Int {
        state.withLock { $0.cache.reduce(0) { $0 + $1.data.count } }
    }

    func setCacheLimit(_ limit: Int) {
        state.withLock {
            $0.limit = max(1, limit)
            $0.trim()
        }
    }

    func clearCache() {
        state.withLock { $0.wipeAll() }
    }

    func close() {
        state.withLock {
            if $0.fd >= 0 {
                Darwin.close($0.fd)
                $0.fd = -1
            }
            $0.wipeAll()
        }
    }

    func chunk(_ index: Int) throws -> Data {
        guard (0..<chunkCount).contains(index) else { throw JournalFailure.invalid }
        try Task.checkCancellation()
        guard try session.read() == key else { throw JournalFailure.busy }
        return try state.withLock { st in
            guard st.fd >= 0 else { throw JournalFailure.busy }
            if let hit = st.cache.firstIndex(where: { $0.index == index }) {
                let entry = st.cache.remove(at: hit)
                st.cache.append(entry)
                return entry.data
            }
            try Task.checkCancellation()
            guard try session.read() == key else { throw JournalFailure.busy }
            let plainLength = Int(min(UInt64(FileFrames.chunk), mediaSize - UInt64(index) * UInt64(FileFrames.chunk)))
            let plain: Data
            if let derived {
                let frameOffset = Int64(FileFrames.headerLength) + Int64(index) * Int64(FileFrames.chunk + FileFrames.overhead)
                let frameBytes = try Self.preadExact(fd: st.fd, offset: frameOffset, count: plainLength + FileFrames.overhead)
                do {
                    let box = try AES.GCM.SealedBox(combined: frameBytes)
                    plain = try AES.GCM.open(box, using: derived, authenticating: binding + FileFrames.word(UInt64(index + 1)))
                } catch {
                    throw JournalFailure.invalid
                }
            } else {
                let offset = Int64(index) * Int64(FileFrames.chunk)
                plain = try Self.preadExact(fd: st.fd, offset: offset, count: plainLength)
            }
            st.cache.append((index, plain))
            st.trim()
            return plain
        }
    }

    func prefetchChunk(_ index: Int) {
        guard (0..<chunkCount).contains(index), !Task.isCancelled else { return }
        let needed = state.withLock { st in
            st.fd >= 0 && st.limit > 1 && !st.cache.contains(where: { $0.index == index })
        }
        if needed { _ = try? chunk(index) }
    }

    func read(offset: UInt64, count: Int) throws -> Data {
        guard count > 0, offset < mediaSize else { return Data() }
        try Task.checkCancellation()
        guard try session.read() == key else { throw JournalFailure.busy }
        let total = Int(min(UInt64(count), mediaSize - offset))
        if derived == nil {
            return try state.withLock { st in
                guard st.fd >= 0 else { throw JournalFailure.busy }
                try Task.checkCancellation()
                guard try session.read() == key else { throw JournalFailure.busy }
                return try Self.preadExact(fd: st.fd, offset: Int64(offset), count: total)
            }
        }
        var output = Data()
        output.reserveCapacity(total)
        var cursor = offset
        var remaining = total
        while remaining > 0 {
            let index = Int(cursor / UInt64(FileFrames.chunk))
            let inChunk = Int(cursor % UInt64(FileFrames.chunk))
            let data = try chunk(index)
            let take = min(remaining, data.count - inChunk)
            guard take > 0 else { throw JournalFailure.invalid }
            output.append(data[inChunk..<(inChunk + take)])
            cursor += UInt64(take)
            remaining -= take
        }
        return output
    }

    private static func regularSize(_ url: URL) throws -> UInt64 {
        do {
            return try FileFrames.regularSize(url)
        } catch {
            throw JournalFailure.unavailableMedia
        }
    }

    private static func preadExact(fd: Int32, offset: Int64, count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        var buffer = Data(count: count)
        var readSoFar = 0
        try buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { throw JournalFailure.invalid }
            while readSoFar < count {
                let n = Darwin.pread(fd, base.advanced(by: readSoFar), count - readSoFar, off_t(offset + Int64(readSoFar)))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw JournalFailure.invalid
                }
                if n == 0 { throw JournalFailure.invalid }
                readSoFar += n
            }
        }
        return buffer
    }
}
