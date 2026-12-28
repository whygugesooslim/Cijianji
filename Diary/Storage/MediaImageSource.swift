import DiaryDomain
import Foundation
import ImageIO
import Synchronization

// A source is used synchronously, either for a single thumbnail or by one
// viewer actor. ImageIO never shares mutable decode state across requests.
private final class MediaImageSource {
    private final class ImageProviderContext {
        let reader: MediaSliceReader
        let error = Mutex<Error?>(nil)
        var failure: Error? { error.withLock { $0 } }
        init(reader: MediaSliceReader) { self.reader = reader }
    }

    private let source: CGImageSource
    private let context: ImageProviderContext?
    private let session: VaultSession
    let access: UUID
    let url: URL

    init(_ file: MediaFile, in vault: MediaVault, chunks: Int) throws {
        session = vault.session
        guard let access = session.openID else { throw CancellationError() }
        self.access = access
        url = vault.url(for: file)
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        if try session.read() == nil {
            guard let _ = try? FileFrames.regularSize(url) else { throw JournalFailure.unavailableMedia }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { throw JournalFailure.invalid }
            self.source = source
            context = nil
            return
        }
        let slice = try vault.reader(for: file, maxCachedChunks: chunks)
        guard slice.mediaSize > 0, slice.mediaSize <= UInt64(off_t.max) else { throw JournalFailure.invalid }
        let context = ImageProviderContext(reader: slice)
        let retained = Unmanaged.passRetained(context).toOpaque()
        var callbacks = CGDataProviderDirectCallbacks(
            version: 0,
            getBytePointer: nil,
            releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, position, count in
                guard let info, count > 0, position >= 0 else { return 0 }
                let ctx = Unmanaged<ImageProviderContext>.fromOpaque(info).takeUnretainedValue()
                if ctx.failure != nil { return 0 }
                do {
                    var copied = 0
                    while copied < count {
                        let offset = UInt64(position) + UInt64(copied)
                        guard offset < ctx.reader.mediaSize else { break }
                        let length = min(count - copied, FileFrames.chunk - Int(offset % UInt64(FileFrames.chunk)))
                        let bytes = try ctx.reader.read(offset: offset, count: length)
                        guard !bytes.isEmpty else { break }
                        bytes.copyBytes(to: buffer.advanced(by: copied).assumingMemoryBound(to: UInt8.self), count: bytes.count)
                        copied += bytes.count
                    }
                    return copied
                } catch {
                    ctx.error.withLock { $0 = error }
                    return 0
                }
            },
            releaseInfo: { info in
                guard let info else { return }
                Unmanaged<ImageProviderContext>.fromOpaque(info).release()
            }
        )
        guard let provider = CGDataProvider(directInfo: retained, size: off_t(slice.mediaSize), callbacks: &callbacks) else {
            Unmanaged<ImageProviderContext>.fromOpaque(retained).release()
            throw JournalFailure.invalid
        }
        guard let source = CGImageSourceCreateWithDataProvider(provider, options) else {
            if let failure = context.failure { throw failure }
            throw JournalFailure.invalid
        }
        self.source = source
        self.context = context
    }

    deinit { context?.reader.close() }

    func read<T>(_ body: (CGImageSource) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard session.openID == access else { throw CancellationError() }
        let result: T
        do { result = try body(source) }
        catch { throw context?.failure ?? error }
        if let error = context?.failure { throw error }
        try Task.checkCancellation()
        guard session.openID == access else { throw CancellationError() }
        return result
    }
}

extension MediaVault {
    func thumbnail(_ file: MediaFile, pixels: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return try withImageSource(file) { source in
            try Task.checkCancellation()
            guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try Task.checkCancellation()
            return decoded
        }
    }

    func withImageSource<T>(_ file: MediaFile, _ body: (CGImageSource) throws -> T) throws -> T {
        try MediaImageSource(file, in: self, chunks: 1).read(body)
    }
}

/// Lifetime is one zoom session. Keep ImageIO metadata and at most two
/// decrypted chunks, never a full-resolution decoded bitmap.
actor ImageRegionReader {
    private var input: MediaImageSource?
    #if DEBUG
    private(set) var openCount = 0
    #endif

    func read<T: Sendable>(_ file: MediaFile, in vault: MediaVault, chunks: Int,
                           _ body: @Sendable (CGImageSource) throws -> T) throws -> T {
        try Task.checkCancellation()
        if input?.access != vault.session.openID || input?.url != vault.url(for: file) {
            input = nil
        }
        if input == nil {
            input = try MediaImageSource(file, in: vault, chunks: chunks)
            #if DEBUG
            openCount += 1
            #endif
        }
        guard let input else { throw JournalFailure.unavailableMedia }
        do { return try input.read(body) }
        catch {
            self.input = nil
            throw error
        }
    }
}
