import AppKit

/// One window, one opening. Hand the decoded rows to their views without
/// letting a temporary preview become a cache shared across visits.
@MainActor
final class DesktopFirstScreen {
    private let access: UUID
    private var images = [UUID: CGImage]()
    private(set) var unavailable = Set<UUID>()

    private init(access: UUID) { self.access = access }

    func take(_ file: MediaFile, access: UUID) -> CGImage? {
        guard self.access == access else { return nil }
        return images.removeValue(forKey: file.id)
    }

    static func header(_ height: CGFloat) -> CGFloat { min(124, max(84, height * 0.135)) }
    static func inset(_ height: CGFloat) -> CGFloat { min(40, height * 0.035) }

    static func pixels(_ length: CGFloat, scale: CGFloat) -> Int {
        max(1, min(2560, Int(ceil(length * scale / 64)) * 64))
    }

    static func prepare(_ parts: [Passage], in media: MediaVault, size: CGSize, scale: CGFloat,
                        editing: Bool, recorded: [Passage]? = nil) async throws -> DesktopFirstScreen? {
        try Task.checkCancellation()
        guard let access = media.session.openID else { throw CancellationError() }
        guard parts.contains(where: { $0.blocks.contains { $0.kind == .photo || $0.kind == .drawing } })
        else { return nil }
        let page = DesktopFirstScreen(access: access)
        let measure = PaperMeasure(width: size.width, room: 0.6, height: size.height)
        let rows = targets(parts, size: size, scale: scale, measure: measure, editing: editing)
        for (file, pixels) in rows {
            try Task.checkCancellation()
            guard media.session.openID == access else { throw CancellationError() }
            do { page.images[file.id] = try await DesktopImages.shared.load(file, in: media, pixels: pixels) }
            catch {
                guard !Task.isCancelled, !(error is CancellationError), access == media.session.openID
                else { throw CancellationError() }
                guard await DiaryImages.canKeepReference(file, recorded: recorded, in: media, after: error)
                else { throw JournalFailure.unavailableMedia }
                page.unavailable.insert(file.id)
            }
        }
        try Task.checkCancellation()
        guard media.session.openID == access else { throw CancellationError() }
        return rows.isEmpty ? nil : page
    }

    // Measure only the opening rows. Never walk the full album to open a note.
    private static func targets(_ parts: [Passage], size: CGSize, scale: CGFloat, measure: PaperMeasure,
                                editing: Bool) -> [(MediaFile, Int)] {
        var result = [(MediaFile, Int)]()
        var y = header(size.height) + inset(size.height)
        let body = InkParagraph.body.size
        func height(_ block: DiaryBlock) -> CGFloat {
            let text = JournalTypography.page(block, bodySize: body, editing: editing)
            let rect = text.boundingRect(with: CGSize(width: measure.text, height: size.height),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
            let minimum = body * JournalTypography.pageScale * (block.supportsCaption ? 1.2 : 1.78)
            return ceil(max(minimum, rect.height)) + 2
        }
        for part in parts {
            for block in part.blocks {
                guard y < size.height else { return result }
                switch block.kind {
                case .text:
                    if editing || !block.isEmpty { y += height(block) }
                case .audio:
                    y += 7 + 36 * CGFloat(block.assets.count)
                case .drawing, .photo:
                    y += 16
                    for row in measure.rows(for: block) {
                        guard y < size.height else { return result }
                        for file in row.photos {
                            let width = row.height * DiaryImages.ratio(file)
                            result.append((file, pixels(max(width, row.height), scale: scale)))
                        }
                        y += row.height + DiaryImages.gap
                    }
                    y -= DiaryImages.gap
                    if block.supportsCaption, editing || !block.text.isEmpty { y += 13 + height(block) }
                    else { y += 10 }
                }
            }
            if !part.isEmpty && !part.signature.isEmpty {
                // Count at least the two stamp lines and their fixed padding.
                y += 42 + 2 * 11
            }
        }
        return result
    }
}

extension DesktopBook {
    func prepareImages(_ parts: [Passage], for day: Day, in media: MediaVault,
                       editing: Bool = false, recorded: [Passage]? = nil) async throws -> DesktopFirstScreen? {
        let available = window?.contentView?.bounds.size ?? CGSize(width: 1120, height: 758)
        let paired = reference != nil && reference?.day != day && store?.writing == nil
        let size = PaperMeasure.viewport(available, paired: paired)
        return try await DesktopFirstScreen.prepare(parts, in: media, size: size,
                                                     scale: window?.backingScaleFactor ?? 2, editing: editing,
                                                     recorded: recorded)
    }
}
