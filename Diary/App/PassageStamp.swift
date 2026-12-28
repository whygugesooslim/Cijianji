import DiaryDomain
import Foundation

/// Only the unfinished passage can acquire a new stamp. Its city may arrive
/// before the first attachment, or after the passage has already been saved.
struct PassageStamp {
    /// The sheet opens with a snapshot. An untouched sheet must not overwrite
    /// a newer city, but typing and then clearing a field is still an edit.
    struct LocationEdit {
        let passage: UUID
        var city: String { didSet { if city != oldValue { edited = true } } }
        var place: String { didSet { if place != oldValue { edited = true } } }
        private var edited = false

        init(_ part: Passage) {
            passage = part.id
            city = part.city ?? ""
            place = part.place ?? ""
        }

        mutating func refresh(_ part: Passage?) {
            guard !edited, let part, part.id == passage else { return }
            self = Self(part)
        }

        func save(_ specify: (UUID, String, String) -> Void) {
            if edited { specify(passage, city, place) }
        }
    }

    struct Start: Equatable {
        let session: UUID
        let passage: UUID
        let time: Date
        let offset: Int
        let request = UUID() // A cancelled attempt can be retried at the same instant.
    }

    private var current: Start?
    private var pending = false
    private var city: String?

    mutating func begin(_ passage: UUID, in session: UUID, at time: Date, zone: TimeZone) -> Start? {
        if let current, current.session == session, current.passage == passage, current.time == time { return nil }
        let start = Start(session: session, passage: passage, time: time, offset: zone.secondsFromGMT(for: time))
        current = start
        pending = true
        city = nil
        return start
    }

    mutating func discard(at time: Date? = nil) -> Bool {
        guard pending, time == nil || current?.time == time else { return false }
        self = Self()
        return true
    }

    // Return a request only when the editor did not already start one for this media.
    mutating func apply(to part: inout Passage, previous: Passage?, in session: UUID, at now: Date) -> Start? {
        var request: Start?
        if let previous, let time = previous.beganAt {
            part.beganAt = time
            part.offsetSeconds = previous.offsetSeconds
            part.dateOnly = previous.dateOnly
        } else if !part.isEmpty {
            let time = part.beganAt ?? now
            request = begin(part.id, in: session, at: time, zone: .current)
            if let current {
                part.beganAt = current.time
                part.offsetSeconds = current.offset
                part.city = part.city ?? city
                pending = false
                city = nil
            }
        }
        if part.beganAt != nil { part.modifiedAt = now.advanced(past: previous?.revision) }
        return request
    }

    mutating func receive(_ name: String, for start: Start, in session: UUID?, passages: [Passage]) -> Int? {
        guard start.session == session, start == current,
              let index = passages.firstIndex(where: { $0.id == start.passage }), passages[index].city == nil
        else { return nil }
        if pending {
            city = name
            return nil
        }
        return passages[index].beganAt == start.time ? index : nil
    }

    mutating func specify(_ part: inout Passage, city: String, place: String) {
        // Explicitly clearing a city withdraws permission to fill it.
        if current?.passage == part.id { self = Self() }
        func value(_ text: String) -> String? {
            let words = text.split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return words.isEmpty ? nil : words
        }
        part.city = value(city)
        part.place = part.city == nil ? nil : value(place)
    }
}
