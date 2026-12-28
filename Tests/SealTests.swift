import CryptoKit
import DiaryDomain
import UIKit
import XCTest
@testable import Diary

@MainActor
final class SealTests: XCTestCase {
    func testDirectSealChecksTheLastAttachmentAndKeepsTheDraftForRetry() async throws {
        let root = Sample.root(), now = Sample.midday
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root, access: VaultSession(SymmetricKey(size: .bits256)))
        let image = MediaFile(name: "画.png"), audio = MediaFile(name: "声音.m4a")
        let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { _ in }
        try store.media.save(png, as: image)
        let parts = [Passage(beganAt: now, blocks: [DiaryBlock(kind: .drawing, assets: [image])]),
                     Passage(beganAt: now, blocks: [DiaryBlock(kind: .audio, assets: [audio])])]
        let ticket = try await store.begin(at: now, zone: .gmt)
        let draft = try await store.save(parts, in: ticket, revision: 1, mode: .draft, at: now, zone: .gmt)
        func rejectSeal() async throws {
            do {
                _ = try await store.save(parts, in: ticket, revision: 2, mode: .seal, at: now, zone: .gmt)
                XCTFail("缺件、空件或发现损坏时不能主动封存")
            } catch is MediaVault.IncompleteSeal {}
        }
        try await rejectSeal()
        try store.media.save(Data(), as: audio)
        try await rejectSeal()
        try Data([0]).write(to: store.media.url(for: audio))
        try await rejectSeal()
        let kept = try await store.entry(ticket.day)
        XCTAssertEqual(kept, draft)
        try store.media.save(Data([2]), as: audio)
        try store.media.save(Data([1]), as: image)
        #if DEBUG
        try await JournalStore.$didCheckOriginals.withValue({
            ticket.imageFailures.record(image.id)
        }) { try await rejectSeal() }
        XCTAssertTrue(ticket.imageFailures.snapshot.contains(image.id))
        #else
        ticket.imageFailures.record(image.id)
        #endif
        try await rejectSeal()
        try store.media.save(png, as: image)
        let sealed = try await store.save(parts, in: ticket, revision: 2, mode: .seal, at: now, zone: .gmt)
        XCTAssertEqual(sealed.manualSeal, now)
        XCTAssertEqual(sealed.media, [image, audio])
    }

    func testCancelledSealAndExpiredAuthorizationLeaveTheEditorOpen() async throws {
        let root = Sample.root(), now = Sample.midday
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let ticket = try await store.begin(at: now, zone: .gmt)
        let parts = [Sample.note("仍在书写")]
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.save(parts, in: ticket, revision: 1, mode: .seal, at: now, zone: .gmt)
        }
        do { _ = try await cancelled.value; XCTFail() } catch is CancellationError {}
        let old = try XCTUnwrap(store.media.session.openID)
        store.media.session.lock()
        store.media.session.activate(nil)
        for mode in [SaveMode.seal, .finish] {
            do {
                _ = try await store.save(parts, in: ticket, revision: 1, mode: mode, at: now, zone: .gmt, access: old)
                XCTFail()
            } catch is CancellationError {}
        }
        let target = JournalEntry(day: Day(now - 86_400, zone: .gmt))
        do {
            _ = try await store.changeDay(to: target, from: ticket, parts: parts, revision: 1,
                                          at: now, zone: .gmt, access: old)
            XCTFail()
        } catch is CancellationError {}
        let saved = try await store.save(parts, in: ticket, revision: 1, mode: .finish, at: now, zone: .gmt,
                                         access: store.media.session.openID)
        XCTAssertEqual(saved.passages, parts)
        XCTAssertNil(saved.sealedAt)
    }

    #if DEBUG
    func testSealRejectsConcurrentDraftMoveAndIndependentWriter() async throws {
        let root = Sample.root(), now = Sample.midday
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let audio = MediaFile(name: "声音.m4a")
        try store.media.save(Data([1]), as: audio)
        let recording = Passage(beganAt: now, modifiedAt: now, blocks: [DiaryBlock(kind: .audio, assets: [audio])])
        let moving = Sample.note("移到昨天"), last = Sample.note("后来补写")
        let parts = [recording, moving]
        let ticket = try await store.begin(at: now, zone: .gmt)
        _ = try await store.save(parts, in: ticket, revision: 1, mode: .draft, at: now, zone: .gmt)

        func seal(_ content: [Passage], during change: @escaping @Sendable () async throws -> Void) async throws {
            _ = try await JournalStore.$didCheckOriginals.withValue({
                do { try await change() }
                catch { XCTFail("核对期间的写入失败，不能当作封存冲突。\(error)"); throw error }
            }) {
                try await store.save(content, in: ticket, revision: 4, mode: .seal, at: now, zone: .gmt)
            }
            XCTFail("不能用核对前的稿件覆盖后来的改动")
        }

        // Both drafts have a lower revision than the pending seal. The first
        // advances only the revision, and moving a passage changes only the entry.
        let updated = parts + [last]
        for (index, draft) in [parts, updated].enumerated() {
            do {
                try await seal(parts) {
                    _ = try await store.save(draft, in: ticket, revision: index + 2, mode: .draft, at: now, zone: .gmt)
                }
            } catch is JournalStore.DraftChanged {}
            let saved = try await store.entry(ticket.day)
            XCTAssertEqual(saved?.passages, draft)
            XCTAssertNil(saved?.sealedAt)
        }
        do {
            try await seal(updated) {
                _ = try await store.move(moving.id, in: ticket, at: now, zone: .gmt)
            }
        } catch is JournalStore.DraftChanged {}
        let remaining = [recording, last]
        let today = try await store.entry(ticket.day)
        let yesterday = try await store.entry(Day(now - 86_400, zone: .gmt))
        XCTAssertEqual(today?.passages, remaining)
        XCTAssertNil(today?.sealedAt)
        XCTAssertEqual(yesterday?.passages, [moving])

        let other = try JournalStore(folder: root)
        let newer = remaining + [Sample.note("另一个窗口写下的句子")]
        do {
            try await seal(remaining) { _ = try await Sample.write(other, newer) }
        } catch is EditConflict {}
        let kept = try await store.entry(ticket.day)
        XCTAssertEqual(kept?.passages, newer)
        XCTAssertNil(kept?.sealedAt)
        try await store.discardConflictedEdit(ticket)
    }

    func testSealRechecksCancellationAndAuthorizationAndClearsClosingOnRetry() async throws {
        let root = Sample.root(), now = Sample.midday
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let audio = MediaFile(name: "声音.m4a")
        try store.media.save(Data([1]), as: audio)
        let parts = [Passage(beganAt: now, blocks: [DiaryBlock(kind: .audio, assets: [audio])])]
        let ticket = try await store.begin(at: now, zone: .gmt)
        func seal(during change: @escaping @Sendable () async throws -> Void) async throws -> JournalEntry {
            try await JournalStore.$didCheckOriginals.withValue(change) {
                try await store.save(parts, in: ticket, revision: 1, mode: .seal, at: now, zone: .gmt)
            }
        }
        let cancelled = Task { try await seal { withUnsafeCurrentTask { $0?.cancel() } } }
        do { _ = try await cancelled.value; XCTFail() } catch is CancellationError {}
        do {
            _ = try await seal {
                store.media.session.lock()
                store.media.session.activate(nil)
            }
            XCTFail("重新授权后不能提交旧请求")
        } catch is CancellationError {}

        let receipt = "SELECT 1 FROM meta WHERE key='closing'"
        let sealed = try await seal {
            try await store.settle(at: now + 172_800, zone: .gmt)
            XCTAssertEqual(try JournalDatabase(folder: root).query(receipt), 1)
        }
        let saved = try JournalDatabase(folder: root)
        XCTAssertEqual(sealed.manualSeal, now)
        XCTAssertEqual(try saved.entry(ticket.day), sealed)
        XCTAssertEqual(try saved.query(receipt), 0)
    }
    #endif

    func testMissingOriginalDoesNotBlockNaturalExpiry() async throws {
        let root = Sample.root(), now = Sample.midday
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let picture = DiaryBlock(kind: .photo, text: "图注", assets: [MediaFile(name: "待补.png")])
        let saved = try await Sample.write(store, [Passage(beganAt: now, blocks: [picture])])
        let ticket = try await store.begin(saved.day, at: now, zone: .gmt)
        let expired = try await store.save([], in: ticket, revision: 1, mode: .finish, at: now + 172_800, zone: .gmt)
        XCTAssertNotNil(expired.sealedAt)
        XCTAssertNil(expired.manualSeal)
        XCTAssertEqual(expired.passages, saved.passages)
    }
}
