import DiaryDomain
import Foundation
import XCTest

final class JournalEntryTests: XCTestCase {
    private let midday = Date(timeIntervalSince1970: 1_781_611_200) // 2026-06-16 12:00 UTC

    private func note(_ text: String, at time: Date) -> Passage {
        Passage(beganAt: time, modifiedAt: time, blocks: [DiaryBlock(text: text)])
    }

    func testDateOnlyImportKeepsLocalDayAndLeavesRealNoonVisible() throws {
        let noon = note("正午", at: midday)
        let legacy = try JSONEncoder().encode(noon)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("dateOnly"))
        XCTAssertEqual(try JSONDecoder().decode(Passage.self, from: legacy).signature, "6 月 16 日　12:00")

        var imported = note("旧页", at: midday + 6 * 3600)
        imported.offsetSeconds = 8 * 3600
        imported.dateOnly = true
        let saved = try JSONDecoder().decode(Passage.self, from: JSONEncoder().encode(imported))
        XCTAssertEqual(saved.signature, "6 月 17 日")
        XCTAssertEqual(saved.beganAt, imported.beganAt)
        XCTAssertEqual(saved.modifiedAt, imported.modifiedAt)
    }

    func testPageSelectionDistinguishesTwoVersionsOfTheSamePassage() {
        let original = note("原文", at: midday)
        var draft = original
        draft.blocks[0].text = "旧设备上的改稿"
        var entry = JournalEntry(day: Day(midday), passages: [original], late: [draft])
        XCTAssertEqual(entry.readingPage(late: false).passages, [original])
        XCTAssertEqual(entry.readingPage(late: true).passages, [draft])
        XCTAssertEqual(entry.readingPage(late: false, containing: draft.id).passages, [draft])
        entry.passages = []
        XCTAssertTrue(entry.readingPage(late: false).late)
        entry.passages = [original]
        entry.late = []
        XCTAssertFalse(entry.readingPage(late: true).late)
    }

    func testRejectedEditsLeaveTheOriginalPageIntact() {
        let original = JournalEntry(day: Day(midday, zone: .gmt), passages: [note("原文", at: midday)])
        var entry = original
        let part = note("新稿", at: midday + 1)
        XCTAssertThrowsError(try entry.setContent([part, part], at: midday + 2)) {
            guard case JournalFailure.invalid = $0 else { return XCTFail("重复段号应当报错") }
        }
        XCTAssertEqual(entry, original)
        for automatic in [false, true] {
            entry = original
            entry.seal(at: midday + 2, automatic: automatic)
            let sealed = entry
            XCTAssertThrowsError(try entry.setContent([], at: midday + 3)) {
                guard case JournalFailure.sealed = $0 else { return XCTFail("封存后的原页不可改写") }
            }
            XCTAssertEqual(entry, sealed)
        }
    }

    func testOfflineRevisionAndIndependentSealsSurviveAllOrders() throws {
        let t = midday
        let day = Day(t, zone: .gmt)
        let original = note("原文", at: t + 5)
        let draft = note("初稿", at: t + 8)
        var final = draft
        final.modifiedAt = t + 25
        final.blocks[0].text = "终稿"
        var a = JournalEntry(day: day, passages: [original])
        a.seal(at: t + 10)
        let b = JournalEntry(day: day, passages: [draft])
        let c = JournalEntry(day: day, passages: [final])

        func check(_ entries: [JournalEntry], body: [Passage], late: [Passage], fixed: Set<UUID>? = nil) throws {
            for entry in entries { try entry.validate() }
            let first = entries[0].merging(entries[1]).merging(entries[2])
            XCTAssertEqual(first.passages, body)
            XCTAssertEqual(first.late, late)
            if let fixed { XCTAssertEqual(first.fixedIDs, fixed) }
            try first.validate()
            for i in entries.indices {
                for j in entries.indices where i != j {
                    let x = entries[i], y = entries[j], z = entries[3 - i - j]
                    let left = x.merging(y).merging(z)
                    let right = x.merging(y.merging(z))
                    XCTAssertEqual(left, first)
                    XCTAssertEqual(right, first)
                    let decoded = try JSONDecoder().decode(JournalEntry.self, from: JSONEncoder().encode(left))
                    XCTAssertEqual(decoded.merging(z).merging(y).merging(x), first)
                }
            }
        }
        try check([a, b, c], body: [original], late: [final], fixed: [original.id])
        var fixed = b
        fixed.seal(at: t + 20)
        let deletion = JournalEntry(day: day, removals: [draft.id: t + 9])
        try check([a, fixed, deletion], body: [original, draft], late: [], fixed: [original.id, draft.id])
        try check([a, fixed, c], body: [original, draft], late: [final], fixed: [original.id, draft.id])
        var third = final
        third.modifiedAt = t + 9
        var anotherSeal = JournalEntry(day: day, passages: [third])
        anotherSeal.seal(at: t + 30)
        try check([a, fixed, anotherSeal], body: [original, draft], late: [third], fixed: [original.id, draft.id])

        // Two replicas share a draft. One seals it intact, one first removes
        // the last passage. A third, independent seal shifts both to late.
        var p1 = note("p1", at: t + 14)
        p1.modifiedAt = t + 19
        let p16 = note("p16", at: t + 34)
        var both = JournalEntry(day: day, passages: [p1, p16])
        var deleted = both
        both.seal(at: t + 60)
        try deleted.setContent([p1], at: t + 35)
        deleted.seal(at: t + 56)
        try check([a, both, deleted], body: [original], late: [p1, p16])

        // Same timestamp, different text, plus deletions and a later version
        // of C. Neither D nor a second copy of A should reappear on replay.
        let one = note("A c", at: t + 1)
        let two = note("C c", at: t + 2)
        let three = note("D a", at: t + 3)
        let open = JournalEntry(day: day, passages: [one, two, three])
        var changed = two
        changed.blocks[0].text = "C b"
        var manual = JournalEntry(day: day, passages: [one, changed])
        manual.seal(at: t + 3)
        var removed = JournalEntry(day: day, removals: [one.id: t + 3, UUID(): t + 4, three.id: t + 6])
        removed.seal(at: t + 7)
        var newer = note("C c", at: t + 8)
        newer.id = two.id
        removed.late = [newer]
        try check([open, manual, removed], body: [one, changed], late: [newer])

        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: Any])
        record.removeValue(forKey: "sealedAt")
        let missingTime = try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: record))
        XCTAssertThrowsError(try missingTime.validate())
        var missingPassage = both.merging(deleted)
        missingPassage.late.removeAll()
        XCTAssertThrowsError(try missingPassage.validate())
    }

    func testSealAndDeletionOrderAcrossClockOffsets() throws {
        let t = midday, day = Day(t, zone: .gmt)
        let draft = note("底稿", at: t + 1)
        let other = note("独立落笔", at: t + 2)
        var samples = [JournalEntry]()
        for cutoff: Double in [0, -10, 5, 10, 20] {
            func add(_ source: JournalEntry) {
                var entry = source
                if cutoff != 0 { entry.seal(at: t + abs(cutoff), automatic: cutoff < 0) }
                samples.append(entry)
            }
            for delta: Double in [2, 6, 15] {
                var edit = draft
                edit.modifiedAt = t + delta
                edit.blocks[0].text = "修订 \(delta)"
                add(JournalEntry(day: day, passages: [edit]))
                add(JournalEntry(day: day, passages: [other], removals: [draft.id: t + delta]))
            }
            if cutoff != 0 { add(JournalEntry(day: day, passages: [other])) }
        }
        var accepted = 0, held = 0
        for (i, a) in samples.enumerated() {
            try a.validate()
            for j in i..<samples.count {
                let b = samples[j], pair = a.merging(b)
                XCTAssertEqual(pair, b.merging(a))
                XCTAssertEqual(pair.merging(a), pair)
                XCTAssertEqual(pair.merging(b), pair)
                for c in samples[j...] {
                    // Commutativity above leaves three distinct pairings.
                    let results = [pair.merging(c), a.merging(b.merging(c)), a.merging(c).merging(b)]
                    let valid = results.map { $0.preservingSeals(from: [a, b, c]) != nil }
                    XCTAssertEqual(Set(valid).count, 1)
                    guard valid[0] else { held += 1; continue }
                    accepted += 1
                    XCTAssertEqual(results[0], results[1])
                    XCTAssertEqual(results[0], results[2])
                    try results[0].validate()
                    XCTAssertEqual(results[0].merging(c).merging(b).merging(a), results[0])
                }
            }
        }
        XCTAssertEqual(accepted + held, 7140)
        XCTAssertGreaterThanOrEqual(accepted, 6997)
    }

    func testFirstPairingDoesNotImplyThePeerSealedTheLocalDraft() throws {
        let day = Day(midday, zone: .gmt)
        let draft = note("配对之前", at: midday)
        let local = JournalEntry(day: day, passages: [draft])
        let fixed = note("另一台设备", at: midday + 5)
        var sealed = JournalEntry(day: day, passages: [fixed])
        sealed.seal(at: midday + 10)
        let removed = JournalEntry(day: day, removals: [draft.id: midday + 20])
        let joined = try XCTUnwrap(JournalEntry.merging([sealed, removed], into: local, joiningDraft: true))
        XCTAssertEqual(joined.passages, [draft, fixed])
        XCTAssertEqual(joined.fixedIDs, [fixed.id])
        XCTAssertEqual(try JournalEntry.merging([removed], into: joined, joiningDraft: false), joined)
        let known = try XCTUnwrap(JournalEntry.merging([sealed, removed], into: local, joiningDraft: false))
        XCTAssertEqual(known.passages, [fixed])
        XCTAssertEqual(known.removals, removed.removals)
        let other = JournalEntry(day: Day(midday - 86400, zone: .gmt))
        XCTAssertThrowsError(try JournalEntry.merging([other], into: local, joiningDraft: true))
    }

    func testOnlySeparateValidPassagesCanShareAnOriginalDuringMerge() throws {
        let day = Day(midday, zone: .gmt), file = MediaFile(name: "桥.jpg")
        var a = note("甲", at: midday), b = note("乙", at: midday + 1)
        a.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        b.blocks.append(DiaryBlock(kind: .photo, assets: [file]))
        let local = JournalEntry(day: day, passages: [a])
        let other = JournalEntry(day: day, passages: [b])
        for (first, second) in [(local, other), (other, local)] {
            do { _ = try JournalEntry.merging([second], into: first, joiningDraft: false); XCTFail() }
            catch let shared as JournalEntry.SharedOriginals {
                XCTAssertEqual(shared.passages, [a.id, b.id])
                XCTAssertThrowsError(try shared.candidate.validate())
            }
        }
        var frozen = local, alsoFrozen = other
        frozen.seal(at: midday + 3)
        let deleted = JournalEntry(day: day, passages: [b], removals: [a.id: midday + 2])
        alsoFrozen.seal(at: midday + 4)
        do { _ = try JournalEntry.merging([deleted], into: frozen, joiningDraft: false); XCTFail() }
        catch let shared as JournalEntry.SharedOriginals {
            XCTAssertEqual(shared.passages, [b.id])
            XCTAssertTrue(shared.candidate.passages.contains(a))
            XCTAssertEqual(shared.candidate.removals[a.id], midday + 2)
        }
        XCTAssertNil(try JournalEntry.merging([alsoFrozen], into: frozen, joiningDraft: false))
        let invalid = JournalEntry(day: day, passages: [a, b])
        var mismatch = b
        mismatch.blocks[1].assets = [MediaFile(id: file.id, name: "桥.png")]
        b.blocks[1].id = a.blocks[1].id
        for entry in [invalid, JournalEntry(day: day, passages: [mismatch]), JournalEntry(day: day, passages: [b])] {
            do { _ = try JournalEntry.merging([entry], into: local, joiningDraft: false); XCTFail() }
            catch JournalFailure.invalid {}
        }
    }

    func testReplayedOldLatePageKeepsProtectionAcrossClockChanges() throws {
        let day = Day(midday, zone: .gmt)
        var original = note("封存", at: midday)
        var late = note("时钟回拨后另存", at: midday + 4)
        let photo = MediaFile(name: "两页共用.jpg")
        original.blocks.append(DiaryBlock(kind: .photo, assets: [photo]))
        late.blocks.append(DiaryBlock(kind: .photo, assets: [photo]))
        var old = JournalEntry(day: day, passages: [original])
        old.seal(at: midday + 16)
        old.late = [late]
        var copy = late
        copy.modifiedAt = midday + 6
        let replay = JournalEntry(day: day, passages: [copy])
        let deletion = JournalEntry(day: day, removals: [late.id: midday + 25])
        var restored = JournalEntry(day: day, passages: [late])
        restored.reinstating(over: deletion, at: midday + 61)
        let first = try XCTUnwrap(JournalEntry.merging([deletion, restored], into: old, joiningDraft: false))
        let second = try XCTUnwrap(JournalEntry.merging([restored, deletion], into: old, joiningDraft: false))
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.passages, [original])
        XCTAssertEqual(first.late, [late])
        XCTAssertTrue(first.draftProtection.locked.contains(late.id))
        for (local, peer) in [(old, replay), (replay, old)] {
            let merged = try XCTUnwrap(JournalEntry.merging([peer], into: local, joiningDraft: false))
            XCTAssertEqual(merged.passages, [original])
            XCTAssertEqual(merged.late, [copy])
            XCTAssertTrue(merged.draftProtection.locked.contains(late.id))
            XCTAssertNil(try JournalEntry.merging([deletion], into: merged, joiningDraft: false))
        }
    }

    func testReturningOldWritingCannotDisplaceAnotherDraftOrDuplicateAnAttachment() throws {
        let day = Day(midday, zone: .gmt)
        var late = note("旧稿", at: midday + 4)
        let photo = MediaFile(name: "照片.jpg")
        late.blocks.append(DiaryBlock(kind: .photo, assets: [photo]))
        var old = JournalEntry(day: day, passages: [note("封存", at: midday)])
        old.seal(at: midday + 16)
        var replay = old
        old.late = [late]
        replay.passages.append(late)
        var variant = late
        variant.blocks[0].text = "同编号未封存稿"
        var shared = note("另一段", at: midday + 20)
        shared.blocks.append(DiaryBlock(kind: .photo, assets: [photo]))
        for draft in [variant, shared] {
            var occupied = replay
            occupied.appendUnsealed([draft])
            try occupied.validate()
            XCTAssertNil(occupied.preservingSeals(from: [old, occupied]))
        }
        var other = old
        other.appendUnsealed([note("可改", at: midday + 20)])
        replay.appendUnsealed([other.late[1]])
        XCTAssertEqual(replay.preservingSeals(from: [old, old, replay]), other)
    }

    func testOldLatePageNeedsPositiveEvidenceOfAnEditableDraft() throws {
        let original = note("原文", at: midday)
        var late = original
        late.blocks[0].text = "另存"
        late.blocks.append(DiaryBlock(kind: .photo, assets: [MediaFile(name: "照片.jpg")]))
        var old = JournalEntry(day: Day(midday, zone: .gmt), passages: [original])
        old.seal(at: midday + 1)
        var draft = old
        old.late = [late]
        draft.appendUnsealed([late])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        json["unsealedLate"] = []
        let empty = try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(old.matchesBackup(empty))
        XCTAssertTrue(empty.matchesOriginals(in: old))
        for (a, b) in [(old, draft), (draft, old)] {
            XCTAssertFalse(a.matchesBackup(b))
            XCTAssertFalse(a.matchesOriginals(in: b))
        }
        let checked = try XCTUnwrap(draft.preservingSeals(from: [old, draft]))
        XCTAssertEqual(checked, old)
        old.late = [original]
        XCTAssertEqual(draft.preservingSeals(from: [old, draft]), draft)
    }

    func testRestoreBelongsToItsOwnWritingAcrossDeletionAndReplay() throws {
        let t = midday, day = Day(t, zone: .gmt)
        let first = note("原文", at: t + 2)
        var edit = first
        edit.blocks[0].text = "删除前的中间稿"
        edit.modifiedAt = t + 6
        let changed = JournalEntry(day: day, passages: [edit])
        let deleted = JournalEntry(day: day, removals: [first.id: t + 6])
        var recovered = JournalEntry(day: day, passages: [first])
        recovered.reinstating(over: deleted, at: t + 12)
        XCTAssertEqual(changed.merging(deleted).merging(recovered), recovered)
        XCTAssertEqual(recovered.merging(changed).merging(deleted), recovered)
        var sealed = JournalEntry(day: day, passages: [first])
        sealed.seal(at: t + 5)
        var repeatText = first
        repeatText.modifiedAt = t + 12
        var again = JournalEntry(day: day, passages: [repeatText])
        again.seal(at: t + 15)
        let merged = sealed.merging(again)
        XCTAssertEqual(merged.passages, [first])
        XCTAssertTrue(merged.late.isEmpty)
        XCTAssertEqual(merged.merging(changed), merged)
        XCTAssertEqual(sealed.merging(changed).merging(again), merged)
        edit.modifiedAt = t + 12
        let atSameTime = JournalEntry(day: day, passages: [edit])
        let replay = merged.merging(atSameTime)
        XCTAssertEqual(replay, sealed.merging(again.merging(atSameTime)))
        XCTAssertEqual(replay, replay.merging(again).merging(atSameTime))
        try replay.validate()

        // Restoring an explicitly sealed page must still let a peer's
        // unseen edit reach the second page. Test both notification orders.
        let tombstone = JournalEntry(day: day, removals: [first.id: t + 5])
        var reinstated = sealed
        reinstated.reinstating(over: tombstone, at: t + 20)
        let expected = sealed.merging(changed)
        XCTAssertEqual(expected.late, changed.passages)
        for merged in [reinstated.merging(changed).merging(tombstone),
                       tombstone.merging(reinstated).merging(changed),
                       changed.merging(tombstone).merging(reinstated)] {
            XCTAssertEqual(merged, expected)
            XCTAssertEqual(merged.merging(reinstated), expected)
        }
        var twoPages = expected
        twoPages.reinstating(over: tombstone, at: t + 20)
        XCTAssertEqual(twoPages.merging(tombstone), expected)
    }

    func testMoveCoalescesOnlyTheSameStampedWritingAndRetainsObservedVersion() throws {
        let t = midday, window = WritingWindow(now: t, zone: .gmt)
        let first = note("落笔", at: t)
        var newer = first
        newer.modifiedAt = t + 10
        var source = JournalEntry(day: window.yesterday, passages: [newer])
        var target = JournalEntry(day: window.today, passages: [first])
        for field in [\Passage.city, \Passage.place] {
            var different = target
            different.passages[0][keyPath: field] = "新地点"
            XCTAssertThrowsError(try source.move(first.id, to: &different, in: window))
        }
        var styled = target
        styled.passages[0].blocks[0].styles = [TextRun(start: 0, length: 1, bold: true)]
        XCTAssertThrowsError(try source.move(first.id, to: &styled, in: window))
        XCTAssertEqual(source.passages, [newer])
        try source.move(first.id, to: &target, in: window)
        XCTAssertTrue(source.isEmpty)
        XCTAssertEqual(target.passages, [first])
        var stale = first
        stale.blocks[0].text = "较早的中间稿"
        stale.modifiedAt = t + 9
        XCTAssertEqual(target.merging(JournalEntry(day: window.today, passages: [stale])), target)
    }
}
