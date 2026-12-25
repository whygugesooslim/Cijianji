import Foundation
import ImageIO
import UniformTypeIdentifiers

extension DiaryImages {
    private static func original(_ source: CGImageSource?, drawing: Bool = false) throws -> MediaFile {
        guard let source, let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let rotated = ((properties[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
        let suffix = UTType(type)?.preferredFilenameExtension ?? "img"
        return MediaFile(name: (drawing ? "手绘." : "照片.") + suffix,
                         width: rotated ? height : width, height: rotated ? width : height)
    }

    // The provider owns the URL until its callback returns. Open it there:
    // the descriptor keeps the selected bytes readable after the name is
    // unlinked, without another plaintext file in the app's temporary folder.
    private struct Selection: Sendable {
        let input: FileHandle
        let size: UInt64
        let file: MediaFile

        init(_ url: URL) throws {
            size = try FileFrames.regularSize(url)
            input = try FileHandle(forReadingFrom: url)
            file = try original(CGImageSourceCreateWithURL(url as CFURL,
                                [kCGImageSourceShouldCache: false] as CFDictionary))
        }

        @concurrent func copy(into vault: MediaVault, access: UUID) async throws -> MediaFile {
            defer { try? input.close() }
            func check() throws {
                try Task.checkCancellation()
                guard vault.session.openID == access else { throw CancellationError() }
            }
            try check()
            vault.beginWriteActivity()
            defer { vault.endWriteActivity() }
            try vault.write(vault.url(for: file), size: size, validate: {
                try check()
                guard try FileFrames.atEnd(input) else { throw JournalFailure.invalid }
            }) { count in
                try check()
                return try FileFrames.exactly(count, from: input)
            }
            return file
        }
    }

    @MainActor static func importPhoto(_ provider: NSItemProvider, in vault: MediaVault) async throws -> MediaFile {
        guard let access = vault.session.openID else { throw CancellationError() }
        guard let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) }) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let transfer = Progress(totalUnitCount: 1)
        let selection: Selection = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let child = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                    continuation.resume(with: Result {
                        if transfer.isCancelled { throw CancellationError() }
                        guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                        return try Selection(url)
                    })
                }
                transfer.addChild(child, withPendingUnitCount: 1)
                if transfer.isCancelled { child.cancel() }
            }
        } onCancel: { transfer.cancel() }
        return try await selection.copy(into: vault, access: access)
    }

    // Drawings already exist in memory. Keep their original colour profile and orientation.
    @concurrent static func store(_ data: Data, in vault: MediaVault, drawing: Bool = false) async throws -> MediaFile {
        try Task.checkCancellation()
        let file = try original(CGImageSourceCreateWithData(data as CFData, nil), drawing: drawing)
        try Task.checkCancellation()
        try vault.save(data, as: file)
        return file
    }
}
