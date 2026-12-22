import Foundation

/// A long pasted phrase can share a prefix with thousands of successive
/// starts. Compare aligned groups of four by exact equality, then groups
/// of sixteen, etc. Only descend on a mismatch. Each candidate can skip
/// at most three ideographs, so the work per start is logarithmic.
struct HanProximity {
    private struct Level {
        let width: Int
        let word: [UInt32]
        let field: [UInt32]
    }

    private let pattern: [UInt32]
    private let equivalents: [Character: UInt32]

    init(_ letters: [Unicode.Scalar], literal: Bool) throws {
        var codes = [Character: UInt32]()
        var word = [UInt32]()
        for (i, scalar) in letters.enumerated() {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            if literal { word.append(scalar.value) }
            else {
                let char = Character(scalar)
                if codes[char] == nil { codes[char] = scalar.value }
                word.append(codes[char] ?? scalar.value)
            }
        }
        pattern = word
        equivalents = codes
    }

    /// Overlap by the longest possible unfinished match. Keep indices into
    /// the original string, including when variation selectors were skipped.
    func first(in text: String) throws -> String.Index? {
        let chars = text.unicodeScalars
        let limit = pattern.count + max(1024, pattern.count) + 3
        var field = [UInt32](), positions = [String.Index]()
        var cursor = chars.startIndex, visited = 0
        while cursor < chars.endIndex {
            while cursor < chars.endIndex && field.count < limit {
                if visited.isMultiple(of: 1024) { try Task.checkCancellation() }
                visited += 1
                let index = cursor, scalar = chars[cursor]
                chars.formIndex(after: &cursor)
                if !equivalents.isEmpty, scalar.properties.generalCategory == .nonspacingMark { continue }
                positions.append(index)
                if !scalar.properties.isIdeographic { field.append(0) } // cannot cross a boundary
                else if equivalents.isEmpty { field.append(scalar.value) }
                else { field.append(equivalents[Character(scalar)] ?? .max) }
            }
            let count = field.count - pattern.count + 1 - (cursor == chars.endIndex ? 0 : 3)
            guard count > 0 else { return nil }
            if let start = try find(in: field, count: count) { return positions[start] }
            field.removeFirst(count)
            positions.removeFirst(count)
        }
        return nil
    }

    private func find(in field: [UInt32], count: Int) throws -> Int? {
        var levels = [Level(width: 1, word: pattern, field: field)]
        while let last = levels.last, last.word.count >= 4 {
            let w = last.width
            var table = [SIMD4<UInt32>: UInt32]()
            var word = [UInt32]()
            for i in stride(from: 0, through: last.word.count - 4, by: 4) {
                if i.isMultiple(of: 1024) { try Task.checkCancellation() }
                let group = SIMD4(last.word[i], last.word[i + 1], last.word[i + 2], last.word[i + 3])
                let id = table[group] ?? UInt32(table.count + 1)
                table[group] = id
                word.append(id)
            }
            var ids = [UInt32](repeating: 0, count: field.count - 4 * w + 1)
            for i in ids.indices {
                if i.isMultiple(of: 1024) { try Task.checkCancellation() }
                let items = last.field
                guard items[i] != 0 else { continue }
                let group = SIMD4(items[i], items[i + w], items[i + 2 * w], items[i + 3 * w])
                ids[i] = table[group] ?? 0
            }
            levels.append(Level(width: 4 * w, word: word, field: ids))
        }
        for start in 0..<count {
            if start.isMultiple(of: 128) { try Task.checkCancellation() }
            guard field[start] == pattern[0] else { continue }
            var offset = 0, skipped = 0, index = levels.count - 1
            while offset < pattern.count {
                let pos = start + offset + skipped
                guard pos + pattern.count - offset <= field.count else { break }
                let level = levels[index]
                if level.width <= pattern.count - offset,
                   level.word[offset / level.width] == level.field[pos] {
                    offset += level.width
                    while index + 1 < levels.count, offset.isMultiple(of: levels[index + 1].width) { index += 1 }
                } else if index > 0 {
                    index -= 1
                } else {
                    guard skipped < 3, field[pos] != 0 else { break }
                    skipped += 1
                }
            }
            if offset == pattern.count { return start }
        }
        return nil
    }
}
