import AppKit
import DiaryDomain

/// A read-only projection of one result. Only the selected passage needs a
/// conversion from the index's UTF-8 position to AppKit's UTF-16 ranges.
struct DesktopSearchPreview {
    let passage: Passage
    let late: Bool
    let location: Bool
    private(set) var firstBlock: UUID?
    private(set) var marks: [UUID: [NSRange]] = [:]

    init?(_ match: Match, in entry: JournalEntry) {
        guard let source = match.source, let part = match.passage(in: entry) else { return nil }
        passage = part
        late = match.late
        location = source.part % 3 != 0
        guard !location else { return }

        let text = part.plainText
        guard let byte = text.utf8.index(text.startIndex, offsetBy: source.offset, limitedBy: text.endIndex),
              let start = String.Index(byte, within: text) else { return nil }
        var ranges: [NSRange] = []
        for mark in source.marks.rangeView {
            guard let from = text.index(start, offsetBy: mark.lowerBound, limitedBy: text.endIndex),
                  let to = text.index(from, offsetBy: mark.count, limitedBy: text.endIndex) else { return nil }
            ranges.append(NSRange(from..<to, in: text))
        }
        // Passage.plainText joins nonempty text and captions with one LF.
        // A quoted phrase can include that separator and span two blocks.
        var base = 0
        for block in part.blocks where !block.text.isEmpty {
            let span = NSRange(location: base, length: block.text.utf16.count)
            for range in ranges {
                let overlap = NSIntersectionRange(span, range)
                guard overlap.length > 0 else { continue }
                if firstBlock == nil { firstBlock = block.id }
                marks[block.id, default: []].append(NSRange(location: overlap.location - base, length: overlap.length))
            }
            base = NSMaxRange(span) + 1
            if let end = ranges.last, base >= NSMaxRange(end) { break }
        }
    }

    // Retain every character, including blank lines, so selection and copying
    // still refer to the original passage. Nothing here reaches an editor.
    @MainActor func render(_ block: DiaryBlock) -> NSAttributedString {
        let ink = JournalTypography.page(block, editing: false, preview: true)
        guard let ranges = marks[block.id], !ranges.isEmpty else { return ink }
        let text = NSMutableAttributedString(attributedString: ink)
        for range in ranges {
            text.addAttribute(.foregroundColor, value: InkTone.gold.color, range: range)
        }
        return text
    }
}
