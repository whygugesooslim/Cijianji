import Foundation

/// A word must fit in a single field. Different words can occur anywhere on the same day.
struct JournalQuery {
    let included: [Word]
    let excluded: [Word]

    init(_ input: String) {
        var remaining = input[...]
        var included = [Word](), excluded = [Word]()
        var seen = Set<Substring>()
        while let start = remaining.firstIndex(where: { !$0.isWhitespace }) {
            remaining = remaining[start...]
            let negative = remaining.first == "-"
            if negative { remaining.removeFirst() }
            let closing: Character? = switch remaining.first {
            case "\"": "\""
            case "“": "”"
            default: nil
            }
            if closing != nil { remaining.removeFirst() }
            let end = remaining.firstIndex { char in
                closing.map { $0 == char } ?? char.isWhitespace
            } ?? remaining.endIndex
            let value = remaining[..<end]
            remaining = remaining[end...]
            if closing != nil && !remaining.isEmpty { remaining.removeFirst() }
            guard !value.isEmpty, seen.insert(input[start..<remaining.startIndex]).inserted else { continue }
            if negative {
                excluded.append(Word(String(value), exact: true))
            } else {
                included.append(Word(String(value), exact: closing != nil))
            }
        }
        self.included = included
        self.excluded = excluded
    }

    var empty: Bool { included.isEmpty && excluded.isEmpty }

    /// Bind only necessary conditions. SQL must not discard a possible Unicode or nearby match.
    func statement(media: MediaFilter, dates: ClosedRange<Day>?, missing: String)
        -> (sql: String, values: [String], captions: Bool) {
        var values = [String]()
        if let dates { values = [dates.lowerBound.description, dates.upperBound.description] }
        func bounds(_ table: String) -> String {
            dates == nil ? "" : " AND \(table).day BETWEEN ?1 AND ?2"
        }
        let bit = media.rawValue
        let single = included.count == 1 && excluded.isEmpty
        let mask = bit == 0 ? "" : " AND ((m.ordinary | m.additional) & \(bit))"
        var predicates = ""
        // Bound SQL complexity even for a long paste. Swift verifies every term.
        for word in included.prefix(4) {
            guard let test = word.predicate(binding: &values) else { continue }
            if single {
                predicates = " AND (\(test))"
            } else {
                // Body, city and place occupy separate rows. Join the conditions on day,
                // then check all fields of surviving days, including late exclusions.
                // LIMIT 1 keeps each check a point lookup. Flattening these EXISTS
                // clauses in SQLCipher otherwise sorts entire paragraphs by part.
                predicates += " AND EXISTS (SELECT 1 FROM search_text f WHERE f.day=m.day AND (\(test)) LIMIT 1)"
            }
        }
        // A positive match already has a highlighted excerpt. Only plain
        // browsing and exclusion-only filters need a typed caption preview.
        let captions = included.isEmpty && (media == .photo || media == .drawing)
        let fields = captions ? "m.ordinary,m.additional,c.body,c.late" : "m.ordinary,m.additional"
        let source = captions
            ? "search_media m LEFT JOIN search_caption c ON c.day=m.day AND c.kind=\(bit)"
            : "search_media m"
        let indexed: String
        if empty && bit != 0 {
            indexed = """
                SELECT m.day AS day,0,NULL,0,NULL,0 AS part,\(fields)
                FROM \(source) WHERE 1\(bounds("m"))\(mask)
                """
        } else if single && bit == 0 {
            indexed = """
                SELECT t.day AS day,t.late,t.body,t.simple,NULL,t.part,0,0 FROM search_text t
                WHERE 1\(bounds("t"))\(predicates) AND EXISTS (SELECT 1 FROM search_media m WHERE m.day=t.day)
                """
        } else {
            // Iterate the small media masks before long paragraphs. A left join
            // keeps textless entries for date-only and exclusion-only searches.
            let join = included.isEmpty ? "LEFT JOIN" : "CROSS JOIN"
            let body = empty ? "substr(t.body,1,66)" : "t.body"
            let condition = empty
                ? "t.day=m.day AND t.part=(SELECT min(part) FROM search_text WHERE day=m.day)"
                : "t.day=m.day"
            indexed = """
                SELECT m.day AS day,t.late,\(body),t.simple,NULL,t.part,\(fields)
                FROM \(source) \(join) search_text t ON \(condition)
                WHERE 1\(bounds("m"))\(mask)\(predicates)
                """
        }
        let sql = """
            \(indexed)
            UNION ALL SELECT day,0,NULL,0,entry,0,0,0\(captions ? ",NULL,0" : "") FROM days WHERE \(missing)\(bounds("days"))
            ORDER BY day DESC\(empty ? "" : ",part")
            """
        return (sql, values, captions)
    }

    struct Word {
        let value: String
        let han: [Unicode.Scalar]
        let literalHan: Bool
        let needle: [UInt8]

        init(_ value: String, exact: Bool) {
            self.value = value
            let letters = value.unicodeScalars.filter { $0.properties.generalCategory != .nonspacingMark }
            han = !exact && letters.count >= 2 && letters.allSatisfy(\.properties.isIdeographic) ? Array(letters) : []
            literalHan = value.unicodeScalars.allSatisfy(Self.commonHan)
            needle = literalHan && !han.isEmpty ? Array(value.utf8) : []
        }

        private static func commonHan(_ scalar: Unicode.Scalar) -> Bool {
            (0x3400...0x9FFF).contains(scalar.value)
        }

        func predicate(binding values: inout [String]) -> String? {
            let parameter = "?\(values.count + 1)"
            if literalHan {
                values.append(value)
                if han.isEmpty { return "simple=0 OR instr(body,\(parameter))" }
                let first = "instr(body,substr(\(parameter),1,1))"
                if han.first == han.last { return "simple=0 OR " + first }
                return "simple=0 OR (\(first) AND instr(body,substr(\(parameter),-1,1)))"
            }
            // Mixed words are contiguous. On simple rows only ASCII letters
            // need case folding, so one bound substring suffices even for B站.
            let scalars = value.unicodeScalars
            if scalars.allSatisfy({ (1...127).contains($0.value) || Self.commonHan($0) }) {
                values.append(value)
                if value.utf8.contains(where: { (65...90).contains($0) || (97...122).contains($0) }) {
                    return "simple=0 OR instr(lower(body),lower(\(parameter)))"
                }
            } else {
                // Let Foundation handle complex spelling (Café馆 vs Cafe馆).
                // A literal stretch is unsafe for ideographic proximity queries.
                guard han.isEmpty, let first = scalars.firstIndex(where: Self.commonHan) else { return nil }
                values.append(String(scalars[first...].prefix(while: Self.commonHan)))
            }
            return "simple=0 OR instr(body,\(parameter))"
        }

        func range(in text: String, simple: Bool) -> Range<String.Index>? {
            text.range(of: value, options: literalHan && simple ? .literal : [.caseInsensitive, .diacriticInsensitive])
        }

        // A simple Han match must contain the first two characters, with at
        // most three ideographs between them. Filter misses in SQLite's UTF-8
        // buffer before copying a passage to Swift. Rare supplementary characters
        // go through the full Unicode matcher, which also produces the excerpt.
        func possibleMatch(_ body: UnsafePointer<UInt8>, _ count: Int) -> Bool {
            if needle.isEmpty { return true }
            let word = needle
            guard count >= word.count else { return false }
            return word.withUnsafeBytes { raw in
                let first = raw.baseAddress!
                let second = first + 3
                let end = body + count
                var cursor = body
                while end - cursor >= word.count, let match = memmem(cursor, end - cursor, first, 3) {
                    cursor = UnsafePointer(match.assumingMemoryBound(to: UInt8.self)) + 3
                    var next = cursor
                    var gap = 0
                    while end - next >= 3 {
                        if memcmp(next, second, 3) == 0 { return true }
                        guard gap < 3, next[0] >= 0xe0 else { break }
                        if next[0] >= 0xf0 { return true }
                        let scalar = Int(next[0] & 15) << 12 | Int(next[1] & 63) << 6 | Int(next[2] & 63)
                        guard Unicode.Scalar(scalar)?.properties.isIdeographic == true else { break }
                        next += 3
                        gap += 1
                    }
                }
                return false
            }
        }

        func nearbyStart(in text: String, simple: Bool) -> String.Index? {
            let word = han, literal = simple && literalHan
            guard word.count >= 2 else { return nil }
            // Compare compatibility ideographs by canonical equivalence, keeping
            // original string indices for the excerpt even with variation selectors.
            func same(_ c: Unicode.Scalar, _ i: Int) -> Bool {
                c == word[i] || (!literal && Character(c) == Character(word[i]))
            }
            let chars = text.unicodeScalars
            var cursor = chars.startIndex
            while let start = chars[cursor...].firstIndex(where: { same($0, 0) }) {
                cursor = chars.index(after: start)
                var next = 1, skipped = 0
                for c in chars[cursor...] {
                    if !literal, c.properties.generalCategory == .nonspacingMark { continue }
                    if same(c, next) {
                        next += 1
                        if next == word.count { return start }
                    } else {
                        guard skipped < 3, c.properties.isIdeographic else { break }
                        skipped += 1
                    }
                }
            }
            return nil
        }
    }
}
