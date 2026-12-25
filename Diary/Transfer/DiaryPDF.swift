import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UIKit

enum DiaryPDF {
    static func write(count: Int, media: MediaVault, to url: URL,
                      progress: Progress? = nil, entryAt: (Int) throws -> JournalEntry) throws {
        guard url.isFileURL else { throw JournalFailure.invalid }
        guard count > 0 else { throw JournalFailure.empty }
        let fm = FileManager.default
        let part = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).partial")
        try Data().write(to: part, options: [.withoutOverwriting, .completeFileProtection])
        defer { try? fm.removeItem(at: part) }
        let book = try Book(media: media, to: part, request: progress)
        do {
            for index in 0..<count {
                try autoreleasepool {
                    try book.check()
                    let entry = try entryAt(index)
                    guard !entry.isEmpty else {
                        progress?.completedUnitCount += 1
                        return
                    }
                    book.progress = progress?.transferPart(Int64(entry.media.count) + 1)
                    try book.chapter(entry.day, notes: entry.passages)
                    try book.chapter(entry.day, notes: entry.late, title: entry.additionalTitle)
                    book.progress?.completedUnitCount += 1
                }
            }
            guard book.pages > 0 else { throw JournalFailure.empty }
        } catch {
            book.finish()
            throw error
        }
        book.finish()
        try book.check()
        guard CGPDFDocument(part as CFURL)?.numberOfPages == book.pages else {
            throw JournalFailure.storage("无法完成 PDF，请检查可用空间。")
        }
        if fm.fileExists(atPath: url.path) {
            guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular
            else { throw JournalFailure.invalid }
            _ = try fm.replaceItemAt(url, withItemAt: part, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: part, to: url)
        }
    }

    // A5 at 72 pt/in. Draw into a file context, retaining at most one block and one image row.
    private final class Book {
        private let page = CGRect(x: 0, y: 0, width: 419.53, height: 595.28)
        private let margin: CGFloat = 53
        private let bodyPoints: CGFloat = 11.5
        private var width: CGFloat { page.width - 2 * margin }
        private let ink = CGColor(red: 0.15, green: 0.14, blue: 0.13, alpha: 1)
        private let gold = CGColor(red: 0.52, green: 0.39, blue: 0.22, alpha: 1)
        private let muted = CGColor(red: 0.39, green: 0.35, blue: 0.31, alpha: 1)
        private let context: CGContext
        private let media: MediaVault
        private var y: CGFloat = 0
        private var runningDate = ""
        private(set) var pages = 0
        var progress: Progress?

        private let request: Progress?
        private let access: UUID

        func check() throws {
            guard !Task.isCancelled, request?.isCancelled != true, access == media.session.openID else {
                throw CancellationError()
            }
        }

        init(media: MediaVault, to url: URL, request: Progress?) throws {
            self.media = media
            self.request = request
            guard let id = media.session.openID else { throw CancellationError() }
            access = id
            var box = page
            guard let pdf = CGContext(url as CFURL, mediaBox: &box, nil) else {
                throw JournalFailure.storage("无法创建 PDF。")
            }
            context = pdf
        }

        func finish() {
            if pages > 0 { context.endPDFPage() }
            context.closePDF()
        }

        func chapter(_ day: Day, notes: [Passage], title: String? = nil) throws {
            guard !notes.isEmpty else { return }
            let date = String(format: "%04d  ·  %02d", day.year, day.month)
            let number = String(format: "%02d", day.number)
            let suffix = title.map { "　　 " + $0 } ?? ""
            runningDate = date + "  ·  " + number + suffix
            beginPage()
            label(date + suffix, x: margin, at: y, size: 9, tracking: 1.8)
            y -= 38
            label(number, x: margin - 1, at: y, size: 34, tracking: 0.2)
            y -= 25
            for note in notes {
                let stamp = [note.signature, note.place].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "　")
                let blocks = note.blocks.filter { !$0.isEmpty }
                for (index, block) in blocks.enumerated() {
                    try check()
                    let tail: CGFloat = index == blocks.count - 1 && !stamp.isEmpty ? 23 : 0
                    try autoreleasepool {
                        switch block.kind {
                        case .text:
                            try prose(block, tail: tail)
                        case .photo, .drawing:
                            try pictures(block, tail: tail)
                        case .audio:
                            for file in block.assets { try check(); try audio(file, tail: tail) }
                        }
                    }
                }
                if !stamp.isEmpty { try annotation(stamp, centered: false) }
                y -= 19
            }
        }

        private func beginPage() {
            if pages > 0 { context.endPDFPage() }
            context.beginPDFPage(nil)
            pages += 1
            context.setFillColor(CGColor(red: 0.992, green: 0.985, blue: 0.968, alpha: 1))
            context.fill(page)
            y = page.height - 57
        }

        private func reserve(_ space: CGFloat) {
            if y - space < 45 {
                beginPage()
                label(runningDate, x: margin, at: y, size: 8, tracking: 1.2)
                y -= 24
            }
        }

        private func label(_ text: String, x: CGFloat, at baseline: CGFloat, size: CGFloat, tracking: CGFloat) {
            let string = NSAttributedString(string: text, attributes: [
                .font: CTFontCreateWithName("Georgia" as CFString, size, nil),
                .foregroundColor: gold, .kern: tracking
            ])
            draw(CTLineCreateWithAttributedString(string), x: x, baseline: baseline)
        }

        private func draw(_ line: CTLine, x: CGFloat, baseline: CGFloat) {
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(line, context)
        }

        // Rebuild the supported rich-text runs on paper. The editor's pale inks need
        // a darker value and its screen-specific line heights should not reach print.
        private func printable(_ block: DiaryBlock) -> NSAttributedString {
            let plain = NSMutableAttributedString(string: block.text, attributes: [
                .font: CTFontCreateWithName("STSongti-SC-Regular" as CFString, bodyPoints, nil), .foregroundColor: ink
            ])
            let body = InkParagraph.storedBodySize
            func apply(_ range: NSRange, points: CGFloat, bold: Bool, italic: Bool, underline: Bool,
                       strike: Bool, color: UIColor?, alignment: NSTextAlignment?) {
                let size = min(22, max(9, points * (bodyPoints / body)))
                let typeface = bold ? "STSongti-SC-Bold" : "STSongti-SC-Regular"
                var matrix = CGAffineTransform(a: 1, b: 0, c: italic ? 0.18 : 0, d: 1, tx: 0, ty: 0)
                let font = CTFontCreateWithName(typeface as CFString, size, &matrix)
                var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
                if let color,
                   let values = color.cgColor.converted(to: CGColorSpaceCreateDeviceRGB(), intent: .defaultIntent,
                                                        options: nil)?.components, values.count >= 3 {
                    let r = values[0], g = values[1], b = values[2]
                    if max(r, g, b) - min(r, g, b) > 0.07 {
                        attrs[.foregroundColor] = CGColor(red: max(0, r - 0.43), green: max(0, g - 0.43),
                                                           blue: max(0, b - 0.43), alpha: 1)
                    }
                }
                if underline { attrs[.underlineStyle] = 1 }
                if strike { attrs[.strikethroughStyle] = 1 }
                if let alignment {
                    let flush = NSMutableParagraphStyle()
                    flush.alignment = alignment
                    attrs[.paragraphStyle] = flush
                }
                plain.setAttributes(attrs, range: range)
            }
            if let runs = block.validStyles {
                for run in runs {
                    let heading = (run.paragraph ?? .body) != .body
                    apply(NSRange(location: run.start, length: run.length), points: run.authoredSize ?? body,
                          bold: run.bold == true, italic: run.italic == true, underline: run.underline == true,
                          strike: run.strike == true, color: run.tone?.storedColor,
                          alignment: heading ? .natural : (run.flush == true ? .justified : nil))
                }
            } else if let rich = JournalTypography.legacyText(block) {
                rich.enumerateAttributes(in: NSRange(location: 0, length: rich.length)) { source, range, _ in
                    let original = source[.font] as? UIFont
                    let traits = original?.fontDescriptor.symbolicTraits
                    let style = source[.paragraphStyle] as? NSParagraphStyle
                    apply(range, points: original?.pointSize ?? body,
                          bold: traits?.contains(.traitBold) == true || (source[.strokeWidth] as? NSNumber)?.doubleValue ?? 0 < 0,
                          italic: traits?.contains(.traitItalic) == true || (source[.obliqueness] as? NSNumber)?.doubleValue ?? 0 > 0,
                          underline: (source[.underlineStyle] as? NSNumber)?.intValue ?? 0 != 0,
                          strike: (source[.strikethroughStyle] as? NSNumber)?.intValue ?? 0 != 0,
                          color: source[.foregroundColor] as? UIColor,
                          alignment: style.flatMap { $0.firstLineHeadIndent < 1 ? $0.alignment : nil })
                }
            }
            return plain
        }

        private func prose(_ block: DiaryBlock, tail: CGFloat) throws {
            let text = printable(block)
            let source = text.string as NSString
            let typesetter = CTTypesetterCreateWithAttributedString(text)
            var cursor = 0
            while cursor < text.length {
                let start = cursor
                var next = 0, end = 0
                source.getParagraphStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: start, length: 0))
                if start == end { y -= 12 }
                let font = text.attribute(.font, at: start, effectiveRange: nil) as? UIFont
                let flush = text.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle
                let heading = flush.map(InkParagraph.isHeading) ?? false
                while cursor < end {
                    try check()
                    let indent: CGFloat = cursor == start && flush == nil ? 2 * (font?.pointSize ?? bodyPoints) : 0
                    let space = width - indent
                    let count = min(end - cursor, CTTypesetterSuggestLineBreak(typesetter, cursor, space))
                    guard count > 0 else { throw JournalFailure.invalid }
                    let range = CFRange(location: cursor, length: count)
                    var line = CTTypesetterCreateLine(typesetter, range)
                    if cursor + count < end && !heading {
                        line = CTLineCreateJustifiedLine(line, 1, space) ?? line
                    }
                    var ascent: CGFloat = 0, descent: CGFloat = 0
                    _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
                    let height = max(20.5, ascent + descent + 5.5)
                    let following = cursor + count
                    let more = following < end
                    let lastPair = more && following + CTTypesetterSuggestLineBreak(typesetter, following, width) >= end
                    let keepNext = heading || (more && cursor == start) || lastPair
                    let signatureSpace = next == text.length && (!more || lastPair) ? tail : 0
                    let extra: CGFloat = (keepNext ? height : 0) + signatureSpace
                    reserve(height + extra)
                    let baseline = y - ascent - (height - ascent - descent) / 2
                    draw(line, x: margin + indent, baseline: baseline)
                    text.enumerateAttribute(.strikethroughStyle, in: NSRange(location: cursor, length: count)) { value, span, _ in
                        guard value != nil else { return }
                        let x = CTLineGetOffsetForStringIndex(line, span.location, nil)
                        let stop = CTLineGetOffsetForStringIndex(line, NSMaxRange(span), nil)
                        context.setFillColor(ink)
                        context.fill(CGRect(x: margin + indent + x, y: baseline + ascent * 0.34,
                                            width: stop - x, height: 0.48))
                    }
                    cursor += count
                    y -= height
                }
                cursor = next
                y -= 7
            }
        }

        private func annotation(_ text: String, centered: Bool, tail: CGFloat = 0) throws {
            let value = NSAttributedString(string: text, attributes: [
                .font: CTFontCreateWithName("STSongti-SC-Regular" as CFString, centered ? 10 : 8.4, nil),
                .foregroundColor: muted, .kern: 0.36
            ])
            let typesetter = CTTypesetterCreateWithAttributedString(value)
            var index = 0
            while index < value.length {
                try check()
                let n = CTTypesetterSuggestLineBreak(typesetter, index, width)
                guard n > 0 else { throw JournalFailure.invalid }
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: index, length: n))
                let height: CGFloat = centered ? 16 : 14
                reserve(height + (index + n == value.length ? tail : 0))
                let offset = CTLineGetPenOffsetForFlush(line, centered ? 0.5 : 1, width)
                draw(line, x: margin + offset, baseline: y - height + 4)
                index += n
                y -= height
            }
        }

        private func requireMedia(_ file: MediaFile) throws {
            let url = media.url(for: file)
            guard let size = try? FileFrames.regularSize(url), size > 0
            else { throw JournalFailure.unavailableMedia }
        }

        private func picture(_ file: MediaFile, drawing: Bool) throws -> CGImage {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 1100]
            try requireMedia(file)
            let image: CGImage = try media.withImageSource(file) { input in
                guard let decoded = CGImageSourceCreateThumbnailAtIndex(input, 0, options as CFDictionary) else {
                    throw JournalFailure.invalid
                }
                return decoded
            }
            guard drawing else { return image }
            // Preserve the transparent canvas, darkening only the pale strokes for light paper.
            guard let bitmap = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw JournalFailure.invalid }
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            bitmap.draw(image, in: bounds)
            bitmap.setBlendMode(.sourceAtop)
            bitmap.setFillColor(CGColor(gray: 0, alpha: 0.57))
            bitmap.fill(bounds)
            guard let result = bitmap.makeImage() else { throw JournalFailure.invalid }
            return result
        }

        private func pictures(_ block: DiaryBlock, tail: CGFloat) throws {
            let drawing = block.kind == .drawing
            let caption = block.caption
            var index = 0
            while index < block.assets.count {
                try check()
                try autoreleasepool {
                    let count = drawing || !(block.assets.count - index).isMultiple(of: 2) ? 1 : 2
                    let images = try block.assets[index..<(index + count)].map {
                        try check()
                        return try picture($0, drawing: drawing)
                    }
                    try check()
                    let ratios = images.map { CGFloat($0.width) / CGFloat($0.height) }
                    let total = ratios.reduce(0, +)
                    let gap: CGFloat = count == 1 ? 0 : 7
                    let height = min((width - gap) / total, 227)
                    let last = index + count == block.assets.count
                    // Keep the caption with the last row, even at a page boundary.
                    let space: CGFloat = caption.isEmpty ? 0 : 36
                    reserve(height + 10 + (last ? tail + space : 0))
                    var x = margin + (width - height * total - gap) / 2
                    for (image, ratio) in zip(images, ratios) {
                        context.draw(image, in: CGRect(x: x, y: y - height, width: height * ratio, height: height))
                        x += height * ratio + gap
                    }
                    y -= height + (last ? (caption.isEmpty ? 10 : 4) : 7)
                    index += count
                    progress?.completedUnitCount += Int64(count)
                }
            }
            if !caption.isEmpty {
                try annotation(caption, centered: true, tail: tail + 10)
                y -= 10
            }
        }

        private func audio(_ file: MediaFile, tail: CGFloat) throws {
            // Only the stored waveform and duration go on paper. Opening
            // the reader checks the file and authenticated length, without
            // reading any audio frames. Full verification belongs to backup.
            guard try media.reader(for: file).mediaSize > 0 else { throw JournalFailure.unavailableMedia }
            guard file.duration.isFinite, file.duration >= 0, file.duration < Double(Int32.max) else {
                throw JournalFailure.invalid
            }
            let seconds = Int(file.duration)
            reserve(35 + tail)
            context.setFillColor(gold)
            for i in 0..<46 {
                let samples = file.waveform
                let value = samples.isEmpty ? 0 : samples[i * samples.count / 46]
                let height = max(1, min(16, CGFloat(value) * 16))
                context.fill(CGRect(x: margin + 4 + CGFloat(i) * 2.4, y: y - 13 - height / 2, width: 1, height: height))
            }
            label(String(format: "%d:%02d", seconds / 60, seconds % 60), x: margin + 124, at: y - 16, size: 9, tracking: 0.4)
            y -= 34
            progress?.completedUnitCount += 1
        }
    }
}
