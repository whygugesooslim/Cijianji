import Foundation

// Build KMP once per pasted term. Fold each field incrementally,
// keeping only a term's worth of original positions.
struct LongSearchTerm {
    private let pattern: [Character]
    private let border: [Int]
    private let plain: [UInt32]
    private let bytes: Int

    private static func same(_ a: Character, _ b: Character) -> Bool {
        if a == b { return true }
        // Presentation selectors and decorations can survive folding.
        guard a.unicodeScalars.count > 1 || b.unicodeScalars.count > 1 else { return false }
        return String(a).range(of: String(b), options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
    }

    private static func fold(_ c: Character) -> String? {
        if c.isCased {
            return String(c).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        // Removing a combining mark may separate a conjunct into multiple letters.
        let scalars = c.unicodeScalars
        guard scalars.count > 1, scalars.first?.properties.generalCategory == .otherLetter else { return nil }
        let bare = String(scalars.filter { $0.properties.generalCategory != .nonspacingMark })
        return bare.count > 1 ? bare : nil
    }

    private static func scan(_ text: String,
                             _ visit: (Character, String.Index?, String.Index?) throws -> Bool) throws {
        var start = text.startIndex, steps = 0
        while start < text.endIndex {
            if steps.isMultiple(of: 1024) { try Task.checkCancellation() }
            steps += 1
            let c = text[start], end = text.index(after: start)
            if let byte = c.asciiValue {
                let item = (65...90).contains(byte) ? Character(Unicode.Scalar(byte + 32)) : c
                if try visit(item, start, end) { return }
            } else if let folded = fold(c) {
                // A folded ß may match ss, but never a single s.
                for i in folded.indices {
                    let first = i == folded.startIndex, last = folded.index(after: i) == folded.endIndex
                    if try visit(folded[i], first ? start : nil, last ? end : nil) { return }
                }
            } else if try visit(c, start, end) { return }
            start = end
        }
    }

    private static func advance<T>(_ c: T, _ word: [T], _ table: [Int], _ matched: Int,
                                   _ same: (T, T) -> Bool) throws -> Int {
        var k = matched, checkpoint = matched - 1024
        while k > 0 {
            if same(c, word[k]) { return k + 1 }
            k = table[k - 1]
            if k <= checkpoint { try Task.checkCancellation(); checkpoint = k - 1024 }
        }
        return same(c, word[0]) ? 1 : 0
    }

    init(_ value: String) throws {
        var word = [Character](), table = [Int]()
        try Self.scan(value) { c, _, _ in
            let k = word.isEmpty ? 0 : try Self.advance(c, word, table, table.last ?? 0, Self.same)
            table.append(k)
            word.append(c)
            return false
        }
        // These scalars keep their UTF-8 width and character boundaries
        // in simple rows. Keycaps, joined emoji and CRLF require the full scan.
        let literal = value.unicodeScalars.allSatisfy { s in
            JournalQuery.Word.commonHan(s) || (65...90).contains(s.value) || (97...122).contains(s.value) ||
            (JournalQuery.symbol(s) && !s.properties.isEmoji && !s.properties.isCased)
        }
        plain = literal ? word.compactMap { $0.unicodeScalars.first?.value } : []
        bytes = value.utf8.count
        pattern = word
        border = table
    }

    func first(in text: String, simple: Bool) throws -> Range<String.Index>? {
        try Task.checkCancellation()
        guard !pattern.isEmpty else { return nil }
        var length = 0
        if simple, !plain.isEmpty {
            let chars = text.unicodeScalars
            for (i, index) in chars.indices.enumerated() {
                if i.isMultiple(of: 1024) { try Task.checkCancellation() }
                let s = chars[index].value
                length = try Self.advance((65...90).contains(s) ? s + 32 : s, plain, border, length, ==)
                if length == plain.count {
                    let end = chars.index(after: index)
                    return text.utf8.index(end, offsetBy: -bytes)..<end
                }
            }
            return nil
        }
        var starts = [String.Index?](), cursor = 0
        var result: Range<String.Index>?
        try Self.scan(text) { c, start, end in
            if starts.count < pattern.count { starts.append(start) } else { starts[cursor] = start }
            cursor += 1
            if cursor == pattern.count { cursor = 0 }
            length = try Self.advance(c, pattern, border, length, Self.same)
            if length == pattern.count {
                if let start = starts[cursor], let end { result = start..<end; return true }
                length = border[length - 1]
            }
            return false
        }
        return result
    }
}
