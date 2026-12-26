import Foundation

struct MediaFile: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var width: Int = 0
    var height: Int = 0
    var duration: TimeInterval = 0
    var waveform: [Float] = []

    // Original names belong to the diary. A name from a picker or backup never becomes a path.
    var fileName: String {
        let ext = (name as NSString).pathExtension.lowercased()
        let safe = (1...12).contains(ext.utf8.count) && ext.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0)
        }
        return id.uuidString + "." + (safe ? ext : "bin")
    }
}

// Stable interchange names. Font choices and the two appearance palettes belong to the UI.
enum InkTone: String, Codable, CaseIterable, Sendable {
    case ivory, gold, mist, celadon, apricot, silver
}

enum InkParagraph: String, Codable, CaseIterable, Sendable {
    case body, subhead, title
}

/// A sparse override on the original text, measured in UTF-16 code units.
/// Each range is independent, so unstyled gaps need no record.
struct TextRun: Codable, Equatable, Sendable {
    var start: Int
    var length: Int
    var paragraph: InkParagraph?
    var size: CGFloat?
    var tone: InkTone?
    var bold: Bool?
    var italic: Bool?
    var underline: Bool?
    var strike: Bool?
    var flush: Bool?
}

struct DiaryBlock: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case text, photo, audio, drawing }
    var id = UUID()
    var kind: Kind = .text
    var text = ""
    var styles: [TextRun]? = nil
    // Preserve original bytes on untouched blocks, including sealed entries.
    var legacyRTF: Data? = nil
    var assets: [MediaFile] = []

    enum CodingKeys: String, CodingKey {
        case id, kind, text, styles, legacyRTF = "rtf", assets
    }

    var hasFormatting: Bool { styles != nil || legacyRTF != nil }

    // Check before creating any NSRange. An out-of-bounds range or half an
    // emoji must never reach TextKit. Subtract before adding untrusted lengths.
    var validStyles: [TextRun]? {
        guard let styles, kind == .text, legacyRTF == nil else { return nil }
        let source = text as NSString
        func boundary(_ index: Int) -> Bool {
            index == source.length || !(0xDC00...0xDFFF).contains(source.character(at: index))
        }
        var end = 0
        for run in styles {
            guard run.start >= end, run.start <= source.length, run.length > 0,
                  run.length <= source.length - run.start, boundary(run.start) else { return nil }
            end = run.start + run.length
            guard boundary(end) else { return nil }
            if let size = run.size, !(12...30).contains(size) { return nil }
        }
        return styles
    }

    // A drawing, a single photo and a whole mosaic each own one plain caption.
    // Its text travels with the block through edits, sync and backup.
    var supportsCaption: Bool { kind == .photo || kind == .drawing }

    var caption: String {
        supportsCaption ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    var canGroupPhotos: Bool { kind == .photo && caption.isEmpty }

    var mediaLabel: String {
        switch kind {
        case .photo: "照片"
        case .drawing: "手绘"
        case .audio: "录音"
        case .text: ""
        }
    }

    var isEmpty: Bool {
        kind == .text ? text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : assets.isEmpty
    }
}

struct Passage: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var beganAt: Date? = nil
    var modifiedAt: Date? = nil
    var offsetSeconds = 0
    // Date-only imports still need a sortable instant. Older records carry a real time.
    var dateOnly: Bool? = nil
    var city: String? = nil
    var place: String? = nil
    var blocks: [DiaryBlock] = [DiaryBlock()]

    var isEmpty: Bool { blocks.allSatisfy(\.isEmpty) }
    var plainText: String { blocks.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n") }
    var media: [MediaFile] { blocks.flatMap(\.assets) }

    // A display copy only. Never replace an entry or editor with these labels.
    var textForReading: Self {
        var copy = self
        copy.blocks = blocks.map { block in
            guard block.kind != .text else { return block }
            let count = block.assets.count > 1 ? " × \(block.assets.count)" : ""
            let label = "〔\(block.mediaLabel)\(count)〕"
            return DiaryBlock(id: block.id, text: block.caption.isEmpty ? label : label + "\n" + block.caption)
        }
        return copy
    }

    // A direct photo–photo boundary is a deliberate split. An empty editor
    // between them is just a caret left by an insertion or a deleted caption.
    // Work on the snapshot so deleting the last letter never loses focus.
    var groupingPhotos: Self {
        guard blocks.count >= 3, blocks.contains(where: { $0.kind == .photo }) else { return self }
        var result = self
        result.blocks = []
        var previous: Int?
        for block in blocks {
            if block.canGroupPhotos {
                if let previous, result.blocks.count > previous + 1 {
                    result.blocks.removeSubrange((previous + 1)...)
                    result.blocks[previous].assets += block.assets
                    continue
                }
                previous = result.blocks.count
            } else if block.kind != .text || !block.text.isEmpty {
                previous = nil
            }
            result.blocks.append(block)
        }
        return result
    }

    // The same local date and time are displayed after a change of time zone.
    private var showsLocation: Bool { beganAt != nil && dateOnly != true && city?.isEmpty == false }
    var displayPlace: String? { showsLocation && place?.isEmpty == false ? place : nil }
    var fullSignature: String { [signature, displayPlace].compactMap { $0 }.joined(separator: "　") }

    var signature: String {
        guard let beganAt else { return "" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offsetSeconds) ?? .gmt
        let d = calendar.dateComponents([.month, .day, .hour, .minute], from: beganAt)
        let date = String(format: "%d 月 %d 日", d.month!, d.day!)
        if dateOnly == true { return date }
        let time = String(format: "%02d:%02d", d.hour!, d.minute!)
        return [date, time, showsLocation ? city : nil].compactMap { $0 }.joined(separator: "　")
    }
}
