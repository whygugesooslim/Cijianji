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
    struct Selection: Sendable {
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
            try vault.writeOriginal(file, size: size, validate: {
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

    static func ratio(_ file: MediaFile) -> CGFloat {
        guard file.width > 0 && file.height > 0 else { return 1 }
        return CGFloat(file.width) / CGFloat(file.height)
    }

    struct Row {
        let photos: [MediaFile]
        let height: CGFloat
    }

    static let gap: CGFloat = 5

    /// Keep the original order and fit every row to the same two edges.
    static func rows(_ files: [MediaFile], width: CGFloat, limit: CGFloat = .infinity) -> [Row] {
        let maxHeight = min(width * 1.55, limit)
        let narrow: CGFloat = 1 / 1.55
        var rows: [[MediaFile]] = [], current: [MediaFile] = []
        var sum: CGFloat = 0
        for file in files {
            let aspect = ratio(file)
            if current.count == 3 || (sum >= narrow && (sum + aspect > 3.4 || aspect > 2 || sum > 2)) {
                rows.append(current)
                current = []
                sum = 0
            }
            current.append(file)
            sum += aspect
        }
        guard !current.isEmpty else { return [] }
        // Avoid stranding a tall phone photo by itself after a landscape row.
        if sum < narrow, current.count < 3, var previous = rows.popLast() {
            current.insert(previous.removeLast(), at: 0)
            if !previous.isEmpty { rows.append(previous) }
        }
        rows.append(current)
        // Extremely tall sets may need a narrower rectangle. Limit the whole set
        // together rather than pinching just one row.
        let aspects = rows.map { $0.reduce(CGFloat.zero) { $0 + ratio($1) } }
        let gaps = rows.map { CGFloat($0.count - 1) * gap }
        let fitted = rows.indices.reduce(width) { min($0, maxHeight * aspects[$1] + gaps[$1]) }
        return rows.indices.map { i in
            Row(photos: rows[i], height: max(0, fitted - gaps[i]) / aspects[i])
        }
    }

    // Only a reference already in this entry can survive a failed decode.
    // A cancelled request, a lost grant or a newly inserted image must still fail.
    @concurrent static func canKeepReference(_ file: MediaFile, recorded: [Passage]?, in vault: MediaVault,
                                             after error: Error) async -> Bool {
        guard !Task.isCancelled, !vault.session.locked,
              recorded?.contains(where: { $0.blocks.contains { $0.assets.contains(file) } }) == true else { return false }
        do {
            try vault.checkDirectory()
            switch error {
            case JournalFailure.unavailableMedia:
                return try vault.isMissing(file.fileName)
            case JournalFailure.invalid, CocoaError.fileReadCorruptFile:
                // A failed read alone is inconclusive. Confirm that a regular
                // original can be opened and still fails a tiny fresh decode.
                let url = vault.url(for: file)
                _ = try FileFrames.regularSize(url)
                try FileHandle(forReadingFrom: url).close()
                do { _ = try thumbnail(file, in: vault, pixels: 1) }
                catch JournalFailure.invalid, CocoaError.fileReadCorruptFile { return true }
                return false
            default: return false
            }
        } catch { return false }
    }

    static func readNotice(_ day: Day, partial: Bool) -> String {
        partial ? "\(day) 有图片缺失或损坏。正文、图注和其余附件已保留，补回原件后可重新打开。"
                : "\(day) 的图片未能载入。可以先读正文和图注，稍后重新打开再看原件。"
    }

    struct IncompleteSeal: LocalizedError {
        var errorDescription: String? { "有附件缺失或损坏，暂不能封存。可点「完成」保存退出，补回原件后再试。" }
    }

    // A cached bitmap is not proof that its original still exists. Check the
    // current page's file headers on explicit seal, without decoding the album.
    @concurrent static func requireOriginals(_ parts: [Passage], failed: Bool, in vault: MediaVault) async throws {
        try Task.checkCancellation()
        guard let access = vault.session.openID else { throw CancellationError() }
        guard !failed else { throw IncompleteSeal() }
        let files = parts.flatMap(\.media)
        guard !files.isEmpty else { return }
        try vault.checkDirectory()
        for file in files {
            try Task.checkCancellation()
            guard vault.session.openID == access else { throw CancellationError() }
            do {
                let input = try vault.reader(for: file)
                defer { input.close() }
                guard input.mediaSize > 0 else { throw IncompleteSeal() }
            } catch JournalFailure.invalid { throw IncompleteSeal() }
            catch JournalFailure.unavailableMedia {
                if try vault.isMissing(file.fileName) { throw IncompleteSeal() }
                throw JournalFailure.unavailableMedia
            }
        }
        try Task.checkCancellation()
        guard vault.session.openID == access else { throw CancellationError() }
    }

    static func thumbnail(_ file: MediaFile, in vault: MediaVault, pixels: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return try vault.withImageSource(file) { source in
            try Task.checkCancellation()
            guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try Task.checkCancellation()
            return decoded
        }
    }

    // A floating-point extended space cannot back our 8-bit tile. Keep
    // the source primaries and transfer curve (including linear P3) while
    // converting only the requested pixels into a standard-range surface.
    static func regionContext(width: Int, height: Int, source: CGColorSpace?) -> CGContext? {
        func context(_ space: CGColorSpace) -> CGContext? {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        if let source, source.model == .rgb {
            let output = CGColorSpaceUsesExtendedRange(source) ? CGColorSpaceCreateCopyWithStandardRange(source) : source
            if let tile = context(output) { return tile }
        }
        return CGColorSpace(name: CGColorSpace.sRGB).flatMap(context)
    }

    // Both viewers request a viewport in the displayed, upright orientation.
    static func region(_ source: CGImageSource, rect clamped: CGRect, maxPixels: Int) throws -> CGImage {
        try Task.checkCancellation()
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let full = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { throw CocoaError(.fileReadCorruptFile) }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        let rawW = CGFloat(full.width), rawH = CGFloat(full.height)
        let corners = [
            CGPoint(x: clamped.minX, y: clamped.minY), CGPoint(x: clamped.maxX, y: clamped.minY),
            CGPoint(x: clamped.minX, y: clamped.maxY), CGPoint(x: clamped.maxX, y: clamped.maxY)
        ].map { rawPoint($0, orientation: orientation) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        let bounds = CGRect(x: 0, y: 0, width: rawW, height: rawH)
        let rawRect = CGRect(
            x: (xs.min() ?? 0) * rawW, y: (ys.min() ?? 0) * rawH,
            width: ((xs.max() ?? 1) - (xs.min() ?? 0)) * rawW,
            height: ((ys.max() ?? 1) - (ys.min() ?? 0)) * rawH
        ).intersection(bounds)
        guard !rawRect.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        // Decode enclosing pixels, then draw the exact fractional viewport.
        // Rounding position and size separately loses the far edge on a pan.
        let crop = rawRect.integral.intersection(bounds)
        let rendered: CGImage? = try autoreleasepool {
            try Task.checkCancellation()
            guard let slice = full.cropping(to: crop) else { return nil }
            let orientedW = orientation >= 5 ? rawRect.height : rawRect.width
            let orientedH = orientation >= 5 ? rawRect.width : rawRect.height
            let scale = min(1, CGFloat(max(1, maxPixels)) / max(orientedW, orientedH))
            let outW = max(1, Int((orientedW * scale).rounded()))
            let outH = max(1, Int((orientedH * scale).rounded()))
            guard let ctx = regionContext(width: outW, height: outH, source: slice.colorSpace) else { return nil }
            ctx.interpolationQuality = .high
            applyOrientationTransform(orientation, width: CGFloat(outW), height: CGFloat(outH), in: ctx)
            let sx = CGFloat(orientation >= 5 ? outH : outW) / rawRect.width
            let sy = CGFloat(orientation >= 5 ? outW : outH) / rawRect.height
            try Task.checkCancellation()
            ctx.draw(slice, in: CGRect(x: (crop.minX - rawRect.minX) * sx,
                                       y: (rawRect.maxY - crop.maxY) * sy,
                                       width: crop.width * sx, height: crop.height * sy))
            return ctx.makeImage()
        }
        guard let rendered else { throw CocoaError(.fileReadCorruptFile) }
        try Task.checkCancellation()
        return rendered
    }

    private static func rawPoint(_ p: CGPoint, orientation: Int) -> CGPoint {
        switch orientation {
        case 2: CGPoint(x: 1 - p.x, y: p.y)
        case 3: CGPoint(x: 1 - p.x, y: 1 - p.y)
        case 4: CGPoint(x: p.x, y: 1 - p.y)
        case 5: CGPoint(x: p.y, y: p.x)
        case 6: CGPoint(x: p.y, y: 1 - p.x)
        case 7: CGPoint(x: 1 - p.y, y: 1 - p.x)
        case 8: CGPoint(x: 1 - p.y, y: p.x)
        default: p
        }
    }

    private static func applyOrientationTransform(_ orientation: Int, width w: CGFloat, height h: CGFloat, in ctx: CGContext) {
        switch orientation {
        case 2: ctx.translateBy(x: w, y: 0); ctx.scaleBy(x: -1, y: 1)
        case 3: ctx.translateBy(x: w, y: h); ctx.rotate(by: .pi)
        case 4: ctx.translateBy(x: 0, y: h); ctx.scaleBy(x: 1, y: -1)
        case 5: ctx.translateBy(x: w, y: h); ctx.rotate(by: .pi / 2); ctx.scaleBy(x: -1, y: 1)
        case 6: ctx.translateBy(x: 0, y: h); ctx.rotate(by: -.pi / 2)
        case 7: ctx.scaleBy(x: -1, y: 1); ctx.rotate(by: .pi / 2)
        case 8: ctx.translateBy(x: w, y: 0); ctx.rotate(by: .pi / 2)
        default: break
        }
    }
}
