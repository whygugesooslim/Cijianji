import AppKit
import DiaryDomain

struct DesktopPaper: Equatable {
    enum Page { case original, additional, writing }

    let day: Day
    let page: Page
    let size: CGSize
    let scale: CGFloat
    let face: JournalFace

    var header: CGFloat { min(124, max(84, size.height * 0.135)) }
    var inset: CGFloat { min(40, size.height * 0.035) }
    var writingSpace: CGFloat { max(90, size.height * 0.21) }
    static let subtitleGap: CGFloat = 30
    static let footer: CGFloat = 78
    static let pageSwitchHeight: CGFloat = 52

    static func viewport(_ available: CGSize, paired: Bool) -> CGSize {
        var size = PaperMeasure.viewport(available, paired: paired)
        if paired && size.width == available.width {
            size.height = max(0, size.height - pageSwitchHeight)
        }
        return size
    }

    @MainActor func measure(search: Bool = false) -> PaperMeasure {
        // Search already accounts for the column gap and outer margins.
        PaperMeasure(width: size.width, room: 0.6, height: size.height, pageMargin: search ? 14 : nil)
    }

    @MainActor func targets(_ parts: [Passage]) -> [(MediaFile, Int)] {
        let editing = page == .writing
        let measure = self.measure()
        let body = InkParagraph.body.size
        var remaining = size.height - header
        if editing {
            // enter appends a blank editor. The focus scroll centres it as far
            // as the space below the last line allows.
            let blank = ceil(body * JournalTypography.pageScale * 1.78) + 2
            remaining -= min((remaining + blank) / 2, blank + writingSpace + Self.footer)
        } else {
            remaining -= inset
            if page == .additional {
                let font = NSFont.preferredFont(forTextStyle: .callout, options: [:])
                remaining -= Self.subtitleGap + ceil(font.ascender - font.descender + font.leading)
            }
        }
        func indices(_ count: Int) -> StrideTo<Int> {
            editing ? stride(from: count - 1, to: -1, by: -1) : stride(from: 0, to: count, by: 1)
        }
        func height(_ block: DiaryBlock) -> CGFloat {
            let text = JournalTypography.page(block, bodySize: body, editing: editing)
            let rect = text.boundingRect(with: CGSize(width: measure.text, height: size.height),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
            let minimum = body * JournalTypography.pageScale * (block.supportsCaption ? 1.2 : 1.78)
            return ceil(max(minimum, rect.height)) + 2
        }
        var result = [(MediaFile, Int)]()
        for p in indices(parts.count) {
            guard remaining > 0 else { break }
            let part = parts[p]
            let stamp: CGFloat = !part.isEmpty && !part.signature.isEmpty ? 42 + 2 * 11 : 0
            if editing { remaining -= stamp }
            for b in indices(part.blocks.count) {
                guard remaining > 0 else { return result }
                let block = part.blocks[b]
                switch block.kind {
                case .text:
                    if editing || !block.isEmpty { remaining -= height(block) }
                case .audio:
                    remaining -= 7 + 36 * CGFloat(block.assets.count)
                case .drawing, .photo:
                    func below() -> CGFloat {
                        block.supportsCaption && (editing || !block.text.isEmpty) ? 13 + height(block) : 10
                    }
                    remaining -= editing ? below() : 16
                    guard remaining > 0 else { return result }
                    let rows = measure.rows(for: block)
                    for r in indices(rows.count) {
                        guard remaining > 0 else { return result }
                        let row = rows[r]
                        for file in row.photos {
                            let length = row.height * max(1, DiaryImages.ratio(file))
                            result.append((file, DesktopFirstScreen.pixels(length, scale: scale)))
                        }
                        remaining -= row.height + DiaryImages.gap
                    }
                    remaining += DiaryImages.gap
                    guard remaining > 0 else { return result }
                    remaining -= editing ? 16 : below()
                }
            }
            if !editing { remaining -= stamp }
        }
        return result
    }
}

/// One window, one opening. Hand the decoded rows to their views without
/// letting a temporary preview become a cache shared across visits.
@MainActor
final class DesktopFirstScreen: WritingPreview {
    #if DEBUG
    @TaskLocal static var beforeDecode: (@MainActor @Sendable (MediaFile) async throws -> Void)?
    #endif
    let paper: DesktopPaper
    let access: UUID
    private var images = [UUID: CGImage]()
    private(set) var unavailable = Set<UUID>()

    init(paper: DesktopPaper, access: UUID) {
        self.paper = paper
        self.access = access
    }

    func image(_ file: MediaFile, access: UUID?) -> CGImage? {
        self.access == access ? images[file.id] : nil
    }

    func take(_ file: MediaFile, access: UUID) -> CGImage? {
        guard self.access == access else { return nil }
        return images.removeValue(forKey: file.id)
    }

    static func pixels(_ length: CGFloat, scale: CGFloat) -> Int {
        max(1, min(2560, Int(ceil(length * scale / 64)) * 64))
    }

    static func prepare(_ parts: [Passage], in media: MediaVault, recorded: [Passage]? = nil,
                        layout: () -> DesktopPaper) async throws -> DesktopFirstScreen? {
        try Task.checkCancellation()
        guard let access = media.session.openID else { throw CancellationError() }
        guard parts.contains(where: { $0.blocks.contains { $0.kind == .photo || $0.kind == .drawing } })
        else { return nil }
        retry: while true {
            let paper = layout()
            let rows = paper.targets(parts)
            guard !rows.isEmpty else { return nil }
            let page = DesktopFirstScreen(paper: paper, access: access)
            func current() throws -> Bool {
                try Task.checkCancellation()
                guard media.session.openID == access else { throw CancellationError() }
                return paper == layout()
            }
            for (file, pixels) in rows {
                #if DEBUG
                try await beforeDecode?(file)
                #endif
                try Task.checkCancellation()
                guard media.session.openID == access else { throw CancellationError() }
                do {
                    page.images[file.id] = try await DesktopImages.shared.load(file, in: media, pixels: pixels)
                } catch {
                    if error is CancellationError { throw error }
                    guard try current() else { continue retry }
                    let keep = await DiaryImages.canKeepReference(file, recorded: recorded, in: media, after: error)
                    guard try current() else { continue retry }
                    guard keep else { throw JournalFailure.unavailableMedia }
                    page.unavailable.insert(file.id)
                    continue
                }
                guard try current() else { continue retry }
            }
            return page
        }
    }
}

extension DesktopBook {
    func paper(for day: Day, page: DesktopPaper.Page, paired: Bool? = nil) -> DesktopPaper {
        let available = window?.contentView?.bounds.size ?? CGSize(width: 1120, height: 758)
        let paired = paired ?? (reference != nil && reference?.day != day && store?.writing == nil)
        return DesktopPaper(day: day, page: page, size: DesktopPaper.viewport(available, paired: paired),
                            scale: window?.backingScaleFactor ?? 2, face: .current)
    }

    func prepareImages(_ parts: [Passage], for day: Day, in media: MediaVault,
                       page: DesktopPaper.Page = .original, recorded: [Passage]? = nil) async throws -> DesktopFirstScreen? {
        try await DesktopFirstScreen.prepare(parts, in: media, recorded: recorded) {
            paper(for: day, page: page)
        }
    }
}
