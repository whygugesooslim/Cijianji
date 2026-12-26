import Foundation

extension MediaFilter {
    // Match the first annotated image of the requested kind, even if an
    // earlier image was uncaptioned. The reader must open the same section.
    func firstCaption(in entry: JournalEntry) -> (text: String, late: Bool)? {
        let kind: DiaryBlock.Kind
        switch self {
        case .photo: kind = .photo
        case .drawing: kind = .drawing
        case .all, .audio: return nil
        }
        for late in [false, true] {
            for passage in late ? entry.late : entry.passages {
                for block in passage.blocks where block.kind == kind && !block.assets.isEmpty {
                    let caption = block.caption
                    if !caption.isEmpty {
                        let text = caption.prefix(66).split(whereSeparator: \.isNewline).joined(separator: " ")
                        return (text, late)
                    }
                }
            }
        }
        return nil
    }
}

/// State for just the day under the SQLite cursor. Copy short snippets, never
/// keep slices pointing at a full passage while looking for the other words.
struct SearchDay {
    // Highlights use Character offsets. CRLF occupies a single Character.
    private func singleLine(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        return String(text.map { $0.isNewline ? " " : $0 })
    }

    let key: String
    let query: JournalQuery
    let media: MediaFilter
    private var fragments: [Fragment?]
    private var exactCount = 0
    private var rejected = false
    private var fallback: (String, Bool)
    private var hasPreview = false

    init(key: String, query: JournalQuery, media: MediaFilter, ordinary: Int, additional: Int,
         caption: (String, Bool)? = nil) {
        self.key = key
        self.query = query
        self.media = media
        fragments = Array(repeating: nil, count: query.included.count)
        if let caption {
            fallback = caption
        } else if query.included.isEmpty {
            let mask = ordinary != 0 ? ordinary : additional
            let kind = media == .all ? MediaFilter.allCases.first { $0.rawValue & mask != 0 } : media
            let late = media == .all ? ordinary == 0 && additional != 0 : ordinary & media.rawValue == 0
            fallback = (kind?.title ?? "日记", late)
        } else {
            fallback = ("", false)
        }
    }

    var exact: Bool { exactCount == fragments.count }
    var finished: Bool { rejected || (exact && query.excluded.isEmpty) }

    // Browsing and fields with no remaining exclusions need only a preview.
    // Read only the displayed prefix. Keep an extra character beyond the
    // cutoff so a split UTF-8 sequence or joined emoji never leaks into it.
    mutating func preview(_ bytes: UnsafeBufferPointer<UInt8>, late: Bool) throws {
        guard media == .all && !hasPreview else { return }
        var length = min(bytes.count, 272)
        while true {
            try Task.checkCancellation()
            let prefix = String(decoding: bytes.prefix(length), as: UTF8.self)
            if length == bytes.count || prefix.prefix(68).count == 68 {
                takePreview(prefix, late: late)
                return
            }
            length = min(bytes.count, length * 2)
        }
    }

    private mutating func takePreview(_ text: String, late: Bool) {
        guard media == .all && !hasPreview else { return }
        let sample = String(text.prefix(66)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !sample.isEmpty {
            fallback = (singleLine(sample), late)
            hasPreview = true
        }
    }

    mutating func consider(_ text: String, part: Int, late: Bool, simple: Bool,
                           bytes: UnsafeBufferPointer<UInt8>? = nil) throws {
        for word in query.excluded {
            try Task.checkCancellation()
            if try word.range(in: text, simple: simple) != nil {
                rejected = true
                return
            }
        }
        if fragments.isEmpty { takePreview(text, late: late); return }
        for (i, word) in query.included.enumerated() where fragments[i]?.exact != true {
            try Task.checkCancellation()
            if simple, let bytes, let body = bytes.baseAddress, try !word.possibleMatch(body, bytes.count) { continue }
            let range = try word.range(in: text, simple: simple)
            let nearby = range == nil && fragments[i] == nil ? try word.nearbyStart(in: text, simple: simple) : nil
            guard let start = range?.lowerBound ?? nearby else { continue }
            fragments[i] = Fragment(text, start: start, range: range, word: word, part: part, late: late,
                                    compact: fragments.count > 1)
            if range != nil { exactCount += 1 }
        }
    }

    func result() throws -> Match? {
        guard !rejected, !fragments.contains(where: { $0 == nil }) else { return nil }
        guard let day = Day(key) else { throw JournalFailure.invalid }
        guard !fragments.isEmpty else { return Match(id: day, excerpt: fallback.0, late: fallback.1) }
        if fragments.count == 1, let first = fragments[0] {
            return Match(id: day, excerpt: singleLine(first.text), late: first.late,
                         highlighted: first.marks, passageIndex: first.passageIndex)
        }
        let hits = fragments.compactMap { $0 }.sorted { ($0.part, $0.offset) < ($1.part, $1.offset) }
        var marks = IndexSet()
        var text = ""
        var previous = -1, end = 0
        // Overlapping windows on one field share their original text. Offsets
        // are in UTF-8 so finding a distant hit never counts the whole prefix.
        for hit in hits {
            let overlap = previous == hit.part ? end - hit.offset : -1
            if overlap < 0 && !text.isEmpty { text += "…" }
            let overlapBytes = max(0, overlap)
            let start = text.utf8.index(text.endIndex, offsetBy: -overlapBytes)
            let base = text[..<start].count
            if overlapBytes < hit.text.utf8.count {
                let first = hit.text.utf8.index(hit.text.startIndex, offsetBy: overlapBytes)
                text += hit.text[first...]
            }
            for position in hit.marks where base + position < 66 { marks.insert(base + position) }
            if text.count >= 66 { break }
            previous = hit.part
            end = hit.offset + max(overlapBytes, hit.text.utf8.count)
        }
        return Match(id: day, excerpt: singleLine(String(text.prefix(66))),
                     late: hits[0].late, highlighted: marks, passageIndex: hits[0].passageIndex)
    }

    private struct Fragment {
        let part: Int
        // JournalDatabase encodes three fields per passage (text, city, place).
        var passageIndex: Int { part / 3 }
        let late: Bool
        let exact: Bool
        let offset: Int
        let text: String
        var marks = IndexSet()

        init(_ field: String, start: String.Index, range: Range<String.Index>?, word: JournalQuery.Word,
             part: Int, late: Bool, compact: Bool) {
            self.part = part
            self.late = late
            exact = range != nil
            var before = field[..<start].suffix(compact ? 3 : 8)
            // The window may catch just the closing punctuation of a
            // previous paragraph. Move the boundary before measuring both
            // the UTF-8 overlap and the character offsets of the highlights.
            if before.startIndex != field.startIndex, let line = before.firstIndex(where: \.isNewline),
               before[..<line].allSatisfy({ $0.isWhitespace || "。！？…，、；：”’」』）》】.,!?;:)]".contains($0) }) {
                before = before[line...].drop(while: \.isWhitespace)
            }
            let leading = before.count
            let length = range.map { field[$0].prefix(58).count }
            let tail = compact ? min(58, (length ?? word.han.count + 3) + 3) : 58
            let after = field[start...].prefix(tail)
            offset = compact ? field.utf8.distance(from: field.startIndex, to: before.startIndex) : 0
            text = String(field[before.startIndex..<after.endIndex])
            if let length {
                marks.insert(integersIn: leading..<(leading + length))
            } else {
                var next = 0
                for (index, char) in after.enumerated() {
                    guard next < word.han.count else { break }
                    if let scalar = char.unicodeScalars.first, Character(scalar) == Character(word.han[next]) {
                        marks.insert(leading + index)
                        next += 1
                    }
                }
            }
        }
    }
}
