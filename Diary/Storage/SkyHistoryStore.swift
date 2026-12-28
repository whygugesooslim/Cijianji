import DiaryDomain
import Foundation
import SQLCipher

extension JournalStore {
    func skyHistory(today: Day) async throws -> (Set<Day>, Day?) {
        guard writing == nil else { return ([], nil) }
        let live = URL.applicationSupportDirectory.appending(path: "Notebook", directoryHint: .isDirectory)
        let defaults: UserDefaults? = folder.standardizedFileURL == live.standardizedFileURL ? .standard : nil
        return try await readDuringRestore { try db.skyHistory(today: today, defaults: defaults) }
    }

    func remember(lights: [Day] = [], visit: Day? = nil, access: UUID) throws {
        guard writing == nil, media.session.openID == access else { return }
        try db.remember(lights: lights, visit: visit)
    }
}

extension JournalDatabase {
    // One small row per lit day. Returning to the river never rewrites the
    // whole set, and a tombstone clears its mark in the same transaction.
    private static let visitKey = "sky.revisit"

    func remember(lights: [Day], visit: Day?) throws {
        try transaction {
            for day in lights {
                try query("""
                    INSERT OR IGNORE INTO meta SELECT 'sky.river.' || day, X'01'
                    FROM days WHERE day=? AND visible=1
                    """, key: day.description)
            }
            if let visit, try hasPastYear(visit) { try setMetadata(Self.visitKey, visit) }
        }
    }

    private func hasPastYear(_ day: Day) throws -> Bool {
        try query("""
            SELECT 1 FROM days WHERE visible=1 AND day < substr(?1,1,4) || '-01-01'
            AND substr(day,6)=substr(?1,6) LIMIT 1
            """, key: day.description) != 0
    }

    func forgetSkyDay(_ day: Day) throws {
        try query("DELETE FROM meta WHERE key='sky.river.' || ?", key: day.description)
        if let visit = try metadata(Self.visitKey, as: Day.self), day.month == visit.month,
           day.number == visit.number, day.year < visit.year, try !hasPastYear(visit) {
            try query("DELETE FROM meta WHERE key=?", key: Self.visitKey)
        }
    }

    func skyHistory(today: Day, defaults: UserDefaults?) throws -> (Set<Day>, Day?) {
        if let defaults, defaults.object(forKey: "riverHighlights") != nil ||
            defaults.object(forKey: "revisitOpenedOn") != nil {
            let old = Set((defaults.stringArray(forKey: "riverHighlights") ?? []).compactMap { UInt64($0, radix: 16) })
            let seed = defaults.string(forKey: "personalSkySeed").flatMap { UInt64($0, radix: 16) }
            // On the first unlock the UI may not have loaded its days yet.
            // Consult the library only once, while importing legacy highlights.
            var kept = [Day]()
            if let seed, !old.isEmpty {
                kept = try days().filter { old.contains($0.lightKey(seed: seed)) }
            }
            let visit = defaults.string(forKey: "revisitOpenedOn") == today.description ? today : nil
            try remember(lights: kept, visit: visit)
            // A failed commit leaves the source intact. Replaying is idempotent.
            defaults.removeObject(forKey: "riverHighlights")
            defaults.removeObject(forKey: "revisitOpenedOn")
        }
        var lights = Set<Day>()
        try query("SELECT substr(key,11) FROM meta WHERE key GLOB 'sky.river.*'") { row in
            if let value = sqlite3_column_text(row, 0), let day = Day(String(cString: value)) { lights.insert(day) }
        }
        let visit = try metadata(Self.visitKey, as: Day.self)
        if let visit, visit != today { try query("DELETE FROM meta WHERE key=?", key: Self.visitKey) }
        return (lights, visit == today ? visit : nil)
    }
}
