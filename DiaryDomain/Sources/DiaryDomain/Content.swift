import Foundation

public struct MediaFile: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public let name: String
    public let width: Int
    public let height: Int
    public var duration: TimeInterval
    public var waveform: [Float]

    public init(id: UUID = UUID(), name: String, width: Int = 0, height: Int = 0,
                duration: TimeInterval = 0, waveform: [Float] = []) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.duration = duration
        self.waveform = waveform
    }

    // Original names belong to the diary. A name from a picker or backup never becomes a path.
    public var fileName: String {
        let ext = (name as NSString).pathExtension.lowercased()
        let safe = (1...12).contains(ext.utf8.count) && ext.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0)
        }
        return id.uuidString + "." + (safe ? ext : "bin")
    }
}

// Stable interchange names. Font choices and the two appearance palettes belong to the UI.
public enum InkTone: String, Codable, CaseIterable, Identifiable, Sendable {
    case ivory, gold, mist, celadon, apricot, silver
    public var id: Self { self }
}

public enum InkParagraph: String, Codable, CaseIterable, Sendable {
    case body, subhead, title
}

/// A sparse override on the original text, measured in UTF-16 code units.
/// Each range is independent, so unstyled gaps need no record.
public struct TextRun: Codable, Equatable, Sendable {
    public let start: Int
    public var length: Int
    public let paragraph: InkParagraph?
    public let size: CGFloat?
    public let tone: InkTone?
    public let bold: Bool?
    public let italic: Bool?
    public let underline: Bool?
    public let strike: Bool?
    public let flush: Bool?

    public init(start: Int, length: Int, paragraph: InkParagraph? = nil, size: CGFloat? = nil,
                tone: InkTone? = nil, bold: Bool? = nil, italic: Bool? = nil,
                underline: Bool? = nil, strike: Bool? = nil, flush: Bool? = nil) {
        self.start = start
        self.length = length
        self.paragraph = paragraph
        self.size = size
        self.tone = tone
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strike = strike
        self.flush = flush
    }
}

public struct DiaryBlock: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, photo, audio, drawing }
    public var id: UUID
    public let kind: Kind
    public var text: String
    public var styles: [TextRun]?
    // Preserve original bytes on untouched blocks, including sealed entries.
    public var legacyRTF: Data?
    public var assets: [MediaFile]

    public init(id: UUID = UUID(), kind: Kind = .text, text: String = "", styles: [TextRun]? = nil,
                legacyRTF: Data? = nil, assets: [MediaFile] = []) {
        self.id = id
        self.kind = kind
        self.text = text
        self.styles = styles
        self.legacyRTF = legacyRTF
        self.assets = assets
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, text, styles, legacyRTF = "rtf", assets
    }

    public var hasFormatting: Bool { styles != nil || legacyRTF != nil }

    // Check before creating any NSRange. An out-of-bounds range or half an
    // emoji must never reach TextKit. Subtract before adding untrusted lengths.
    public var validStyles: [TextRun]? {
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
    public var supportsCaption: Bool { kind == .photo || kind == .drawing }

    public var caption: String {
        supportsCaption ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    public var canGroupPhotos: Bool { kind == .photo && caption.isEmpty }

    public var mediaLabel: String {
        switch kind {
        case .photo: "照片"
        case .drawing: "手绘"
        case .audio: "录音"
        case .text: ""
        }
    }

    public var isEmpty: Bool {
        kind == .text ? text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : assets.isEmpty
    }
}

public struct Passage: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var beganAt: Date?
    public var modifiedAt: Date?
    public var offsetSeconds: Int
    // Date-only imports still need a sortable instant. Older records carry a real time.
    public var dateOnly: Bool?
    public var city: String?
    public var place: String?
    public var blocks: [DiaryBlock]

    public init(id: UUID = UUID(), beganAt: Date? = nil, modifiedAt: Date? = nil, offsetSeconds: Int = 0,
                dateOnly: Bool? = nil, city: String? = nil, place: String? = nil,
                blocks: [DiaryBlock] = [DiaryBlock()]) {
        self.id = id
        self.beganAt = beganAt
        self.modifiedAt = modifiedAt
        self.offsetSeconds = offsetSeconds
        self.dateOnly = dateOnly
        self.city = city
        self.place = place
        self.blocks = blocks
    }

    public var isEmpty: Bool { blocks.allSatisfy(\.isEmpty) }
    public var plainText: String { blocks.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n") }
    public var media: [MediaFile] { blocks.flatMap(\.assets) }

    // A display copy only. Never replace an entry or editor with these labels.
    public var textForReading: Self {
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
    public var groupingPhotos: Self {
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
    public var displayPlace: String? { showsLocation && place?.isEmpty == false ? place : nil }
    public var fullSignature: String { [signature, displayPlace].compactMap { $0 }.joined(separator: "　") }

    public var signature: String {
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
