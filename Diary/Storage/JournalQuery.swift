import DiaryDomain
import Foundation

/// A visible result belongs to one query, library revision and unlocked session.
struct SearchRequest: Hashable, Sendable {
    let term: String
    let filter: MediaFilter
    let dates: ClosedRange<Day>?
    let revision: Int
    let access: UUID

    init?(term: String, filter: MediaFilter, dates: ClosedRange<Day>?, revision: Int, access: UUID?) {
        guard let access else { return nil }
        self.term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        self.filter = filter
        self.dates = dates
        self.revision = revision
        self.access = access
    }

    var empty: Bool { term.isEmpty && filter == .all && dates == nil }
}

extension JournalStore {
    // Revalidate and read in one actor turn. A reordered draft can still have
    // the same passage ID or a valid field index on a different page.
    func previewEntry(for hit: Match, request: SearchRequest) async throws -> JournalEntry? {
        guard hit.passageIndex != nil, request.dates?.contains(hit.id) != false else { return nil }
        return try await readDuringRestore {
            try Task.checkCancellation()
            guard request.access == media.session.openID else { throw CancellationError() }
            let found = try db.matches(request.term, media: request.filter, dates: hit.id...hit.id).first
            guard found == hit, let entry = try db.entry(hit.id), hit.passage(in: entry) != nil else { return nil }
            try Task.checkCancellation()
            guard request.access == media.session.openID else { throw CancellationError() }
            return entry
        }
    }
}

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

    static func symbol(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0xA5, 0xB0, 0xB7, 0xD7, 0xF7, 0x2010...0x2027, 0x2103, 0x2190...0x2199,
             0x2460...0x2473, 0x3000...0x301F, 0xFF01...0xFF65, 0xFFE5:
            return true
        default: return false
        }
    }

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
        // Only a complete literal test can veto a day. Keep decorated digits,
        // emoji clusters and non-literal spellings for the Unicode matcher.
        // A negative spelling in the result means this field is needed
        // only for a preview. The stored search_text flag stays unchanged.
        var spelling = "t.simple"
        if included.isEmpty && (1...4).contains(excluded.count) {
            if excluded.allSatisfy(\.canVeto) {
                let tests = excluded.map { $0.literalTest(binding: &values) }.joined(separator: " OR ")
                predicates += " AND NOT EXISTS (SELECT 1 FROM search_text f WHERE f.day=m.day AND f.simple=1 AND (\(tests)))"
                spelling = "CASE WHEN t.simple=1 THEN -1 ELSE t.simple END"
            } else {
                // An emoji base can rule out a match, never prove it. Compare
                // the full Unicode field if any excluded word is still possible.
                var bindings = values
                let tests = excluded.compactMap { $0.predicate(binding: &bindings) }
                if tests.count == excluded.count {
                    values = bindings
                    spelling = "CASE WHEN \(tests.joined(separator: " OR ")) THEN t.simple ELSE -1 END"
                }
            }
        }
        // A positive match already has a highlighted excerpt. Only plain
        // browsing and exclusion-only filters need a typed caption preview.
        let captions = included.isEmpty && (media == .photo || media == .drawing)
        let fields = captions ? "m.ordinary,m.additional,c.caption,c.late" : "m.ordinary,m.additional"
        let source = captions
            ? "search_media m LEFT JOIN (SELECT day,kind,body AS caption,late FROM search_caption) c ON c.day=m.day AND c.kind=\(bit)"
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
            let condition = empty
                ? "t.day=m.day AND t.part=(SELECT min(part) FROM search_text WHERE day=m.day)"
                : "t.day=m.day"
            indexed = """
                SELECT m.day AS day,t.late,t.body,\(spelling) AS spelling,NULL,t.part,\(fields)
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
        private static let literalLimit = 96
        private let prepared: LongSearchTerm?

        init(_ value: String, exact: Bool) {
            self.value = value
            prepared = value.utf8.count > Self.literalLimit ? try? LongSearchTerm(value) : nil
            let letters = value.unicodeScalars.filter { $0.properties.generalCategory != .nonspacingMark }
            han = !exact && letters.count >= 2 && letters.allSatisfy(\.properties.isIdeographic) ? Array(letters) : []
            literalHan = value.unicodeScalars.allSatisfy(Self.commonHan)
            // Variation selectors are not part of a nearby match. The byte
            // scanner below is only valid for three-byte ideographs.
            if !han.isEmpty && han.allSatisfy(Self.commonHan) {
                needle = literalHan ? Array(value.utf8) : Array(String(letters).utf8)
            } else { needle = [] }
        }

        static func commonHan(_ scalar: Unicode.Scalar) -> Bool {
            scalar.value == 0x3007 || (0x3400...0x9FFF).contains(scalar.value)
        }

        var canVeto: Bool {
            value.utf8.count <= Self.literalLimit &&
                value.unicodeScalars.allSatisfy { (1...127).contains($0.value) || Self.commonHan($0) }
        }

        func literalTest(binding values: inout [String]) -> String {
            values.append(value)
            let parameter = "?\(values.count)"
            if value.utf8.contains(where: { (65...90).contains($0) || (97...122).contains($0) }) {
                return "instr(lower(body),lower(\(parameter)))"
            }
            return "instr(body,\(parameter))"
        }

        func predicate(binding values: inout [String]) -> String? {
            let parameter = "?\(values.count + 1)"
            if literalHan || !needle.isEmpty {
                // Keep SQLite's uninterrupted substring work bounded for
                // quoted repetitions too. Swift checks the entire phrase.
                values.append(han.isEmpty ? String(value.unicodeScalars.prefix(Self.literalLimit / 3)) :
                    (literalHan ? value : String(decoding: needle, as: UTF8.self)))
                if han.isEmpty { return "simple=0 OR instr(body,\(parameter))" }
                let first = "instr(body,substr(\(parameter),1,1))"
                if han.first == han.last { return "simple=0 OR " + first }
                return "simple=0 OR (\(first) AND instr(body,substr(\(parameter),-1,1)))"
            }
            let scalars = value.unicodeScalars
            if canVeto {
                let keys = value.utf8.contains { $0 == 35 || $0 == 42 || (48...57).contains($0) }
                let fallback = keys ? "simple<>1" : "simple=0"
                return "\(fallback) OR " + literalTest(binding: &values)
            }
            // These base letters cannot occur in simple rows, including the
            // decorated-key variant. Complex rows still use the full
            // comparison, including composed/decomposed and case variants.
            if scalars.contains(where: { scalar in
                if scalar.value > 0xFFFF && scalar.properties.isUnifiedIdeograph { return true }
                switch scalar.value {
                case 0x0400...0x052F:
                    // The Cyrillic block also includes ignorable accents.
                    let kind = scalar.properties.generalCategory
                    return kind == .uppercaseLetter || kind == .lowercaseLetter
                case 0x3041...0x3096, 0x30A1...0x30FA, 0xAC00...0xD7A3: return true
                default: return false
                }
            }) { return "simple=0" }
            if !han.isEmpty {
                // Compatibility ideographs may have a different spelling.
                // Any ordinary ideograph is required, but not its neighbours.
                guard let anchor = han.first(where: Self.commonHan) else { return nil }
                values.append(String(anchor))
                return "simple=0 OR instr(body,\(parameter))"
            }
            // An alphabetic suffix is necessary even for a long paste. Never
            // use it alone to reject a day for an exclusion.
            let anchor = value.utf8.count <= Self.literalLimit ? value : String(scalars.suffix(Self.literalLimit / 4))
            let folded = anchor.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            if !folded.isEmpty, folded.utf8.allSatisfy({ (97...122).contains($0) }) {
                values.append(folded)
                return "simple=0 OR instr(lower(body),\(parameter))"
            }
            // A literal Han substring is necessary even in Café馆. For symbols
            // and emoji use one stable base, ignoring presentation selectors.
            if let first = scalars.firstIndex(where: Self.commonHan) {
                values.append(String(scalars[first...].prefix(32).prefix(while: Self.commonHan)))
            } else if let anchor = scalars.first(where: { scalar in
                let category = scalar.properties.generalCategory
                guard category != .uppercaseLetter && category != .lowercaseLetter else { return false }
                return JournalQuery.symbol(scalar) || scalar.properties.isEmoji
            }) {
                values.append(String(anchor))
            } else { return nil }
            return "simple=0 OR instr(body,\(parameter))"
        }

        func range(in text: String, simple: Bool) throws -> Range<String.Index>? {
            if value.utf8.count > Self.literalLimit {
                // Preparation can be cancelled. Never search with a partial table.
                return try (prepared ?? LongSearchTerm(value)).first(in: text, simple: simple)
            }
            return text.range(of: value, options: literalHan && simple ? .literal : [.caseInsensitive, .diacriticInsensitive])
        }

        // A simple Han match must contain the first two characters, with at
        // most three ideographs between them. Filter misses in SQLite's UTF-8
        // buffer before copying a passage to Swift. Rare supplementary characters
        // go through the full Unicode matcher, which also produces the excerpt.
        func possibleMatch(_ body: UnsafePointer<UInt8>, _ count: Int) throws -> Bool {
            if needle.isEmpty { return true }
            let word = needle
            guard count >= word.count else { return false }
            return try word.withUnsafeBytes { raw in
                let first = raw.baseAddress!
                let second = first + 3
                let end = body + count
                var cursor = body
                var nextCheck = 0
                while end - cursor >= word.count {
                    if cursor - body >= nextCheck {
                        try Task.checkCancellation()
                        nextCheck = cursor - body + 4096
                    }
                    let span = min(16_384, end - cursor)
                    guard let match = memmem(cursor, span, first, 3) else {
                        cursor += span - 2
                        continue
                    }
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

        func nearbyStart(in text: String, simple: Bool) throws -> String.Index? {
            let word = han, literal = simple && literalHan
            guard word.count >= 2 else { return nil }
            // Compare compatibility ideographs by canonical equivalence, keeping
            // original string indices for the excerpt even with variation selectors.
            func same(_ c: Unicode.Scalar, _ i: Int) -> Bool {
                c == word[i] || (!literal && Character(c) == Character(word[i]))
            }
            let chars = text.unicodeScalars
            var cursor = chars.startIndex
            var visits = 0, scanned = 0
            while cursor < chars.endIndex {
                if scanned.isMultiple(of: 1024) { try Task.checkCancellation() }
                scanned += 1
                let start = cursor
                chars.formIndex(after: &cursor)
                guard same(chars[start], 0) else { continue }
                // Keep short, ordinary misses allocation-free. Bound repeated
                // prefix comparisons even when punctuation passes both filters.
                if word.count > 32 && visits > scanned * 6 + 256 {
                    return try HanProximity(word, literal: literal).first(in: text)
                }
                var next = 1, skipped = 0
                for c in chars[cursor...] {
                    visits += 1
                    if visits.isMultiple(of: 1024) { try Task.checkCancellation() }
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
