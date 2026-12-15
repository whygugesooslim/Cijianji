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

struct DiaryBlock: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case text, photo, audio, drawing }
    var id = UUID()
    var kind: Kind = .text
    var text = ""
    var rtf: Data? = nil
    var assets: [MediaFile] = []

    // A photo block owns one plain caption, whether it holds one image or a
    // whole mosaic. Its text travels with the same block through sync and backup.
    var caption: String {
        kind == .photo ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    var canGroupPhotos: Bool { kind == .photo && caption.isEmpty }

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
    var signature: String {
        guard let beganAt else { return "" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offsetSeconds) ?? .gmt
        let d = calendar.dateComponents([.month, .day, .hour, .minute], from: beganAt)
        let date = String(format: "%d 月 %d 日", d.month!, d.day!)
        if dateOnly == true { return date }
        let time = String(format: "%02d:%02d", d.hour!, d.minute!)
        return [date, time, city].compactMap { $0 }.joined(separator: "　")
    }
}
