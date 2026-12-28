import CryptoKit
import DiaryDomain
import LocalAuthentication
import Security
import XCTest
@testable import Diary

actor TestCredentials: CredentialStorage {
    var stored: LockCredential?
    var failure = false
    func load() throws -> LockCredential? {
        if failure { throw LockIssue.unavailable }
        return stored
    }
    func set(_ credential: LockCredential?) { stored = credential }
    func breakAccess() { failure = true }
}

final class PrivacyTests: XCTestCase {
    func testArchiveStreamsEveryDayAndLateMediaOnce() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        let source = MediaVault(directory: root.appending(path: "library"))
        let stage = MediaVault(directory: root.appending(path: "restore"))
        let archive = root.appending(path: "test.backup")
        defer { try? fm.removeItem(at: root) }
        let password = "独立备份密码 01"
        let image = MediaFile(name: "../../模拟.jpg")
        let audio = MediaFile(name: "录音.m4a", duration: 10)
        let title = "只保留在加密文件里的文字"
        let text = DiaryBlock(text: title, legacyRTF: Data(repeating: 1, count: 820_000))
        let formatted = DiaryBlock(text: "🌙雨", styles: [TextRun(start: 2, length: 1, size: 18, tone: .gold, underline: true)])
        let photos = DiaryBlock(kind: .photo, assets: [image])
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = JournalEntry(day: Day(start), passages: [Passage(beganAt: start, blocks: [text, photos])])
        let tomorrow = start.addingTimeInterval(86_400)
        let second = JournalEntry(day: Day(tomorrow),
                                  passages: [Passage(beganAt: tomorrow, blocks: [photos])], sealedAt: tomorrow,
                                  late: [Passage(beganAt: tomorrow.addingTimeInterval(5),
                                                 blocks: [formatted, DiaryBlock(kind: .audio, assets: [audio])])])
        let original = Data(repeating: 7, count: (2 << 20) + 17)
        try source.save(original, as: image)
        try source.save(Data([1, 2, 3]), as: audio)
        let entries = [first, second]
        let written = Progress(totalUnitCount: -1)
        try DiaryBackup.write(count: entries.count, media: source, password: password, to: archive, progress: written) {
            entries[$0]
        }
        XCTAssertEqual(written.totalUnitCount, 5)
        XCTAssertTrue(written.isFinished)
        let bytes = try Data(contentsOf: archive)
        XCTAssertNil(bytes.range(of: Data(title.utf8)))
        XCTAssertLessThan(bytes.count, 4 << 20)
        var result = [JournalEntry]()
        let files = try DiaryBackup.read(from: archive, password: password, staging: stage) { day in
            result.append(day)
            return day.day == second.day
        }
        XCTAssertEqual(result, [first, second])
        XCTAssertEqual(Set(files), [stage.url(for: audio), stage.url(for: image)])
        XCTAssertEqual(try stage.load(image), original)
        XCTAssertEqual(try stage.load(audio), Data([1, 2, 3]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: stage.directory.path).count, 2)
        // Never overwrite previously staged files, or a good archive on a failed replacement.
        try stage.save(Data([99]), as: image)
        XCTAssertThrowsError(try DiaryBackup.read(from: archive, password: password, staging: stage) { _ in true })
        XCTAssertEqual(try stage.load(image), Data([99]))
        try fm.removeItem(at: source.url(for: audio))
        let failed = Progress(totalUnitCount: -1)
        XCTAssertThrowsError(try DiaryBackup.write(count: entries.count, media: source, password: password,
                                                    to: archive, progress: failed) { entries[$0] }) { error in
            XCTAssertEqual(error as? BackupSourceIssue, .original(second.day))
            XCTAssertEqual(LibraryLog.category(error), "media")
            XCTAssertTrue(error.localizedDescription.contains(second.day.description))
            XCTAssertFalse(error.localizedDescription.contains(audio.fileName))
        }
        XCTAssertFalse(failed.isFinished)
        XCTAssertEqual(try Data(contentsOf: archive), bytes)
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".partial") })
    }

    func testArchiveRejectsReorderedChunksAndRollsBackOnFailure() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        let source = MediaVault(directory: root.appending(path: "library"))
        let stage = MediaVault(directory: root.appending(path: "restore"))
        let archive = root.appending(path: "test.backup")
        defer { try? fm.removeItem(at: root) }
        let file = MediaFile(name: "照片.jpg")
        let part = Passage(beganAt: .now, blocks: [DiaryBlock(kind: .photo, assets: [file])])
        let day = JournalEntry(day: Day(.now), passages: [part])
        let chunk = 1 << 20
        let password = "临时备份 02"
        try source.save(Data(repeating: 7, count: 2 * chunk + 17), as: file)
        try DiaryBackup.write(count: 1, media: source, password: password, to: archive) { _ in day }
        XCTAssertThrowsError(try DiaryBackup.read(from: archive, password: "错误", staging: stage) { _ in true })
        let skipped = try DiaryBackup.read(from: archive, password: password, staging: stage) { _ in false }
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: stage.url(for: file).path))
        let bytes = try Data(contentsOf: archive)
        // Format 1 adds 12 bytes of nonce and 16 bytes of tag per encrypted frame.
        let frame = chunk + 28
        let start = bytes.count - (8 + 28) - (17 + 28) - 2 * frame
        let mid = start + frame
        var reordered = bytes
        reordered.replaceSubrange(start..<mid, with: bytes[mid..<(mid + frame)])
        reordered.replaceSubrange(mid..<(mid + frame), with: bytes[start..<mid])
        var corrupted = bytes
        corrupted[mid + 1] ^= 1
        for (broken, needed) in [(reordered, true), (corrupted, false), (Data(bytes.dropLast()), true), (bytes + [42], true)] {
            try broken.write(to: archive)
            XCTAssertThrowsError(try DiaryBackup.read(from: archive, password: password, staging: stage) { _ in needed })
            XCTAssertFalse(fm.fileExists(atPath: stage.url(for: file).path))
        }
    }

    func testVerificationRequiresValidContentInsideAuthenticatedFrames() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = root.appending(path: "early.diary")
        let password = "旧备份样本"
        let key = SymmetricKey(size: .bits256)
        let wrapped = try key.withUnsafeBytes { try BackupCipher.seal(Data($0), password: password) }
        let header = Data("DIARYAR".utf8) + [1] + FileFrames.word(UInt64(wrapped.count)) + wrapped
        try header.write(to: archive)
        let file = try FileHandle(forWritingTo: archive)
        try file.seekToEnd()
        let frames = FileFrames(file: file, key: key, header: header)
        let wrong = JournalEntry(day: Day(Sample.midday), late: [Sample.note("没有封存的补记")])
        let data = try JSONEncoder().encode(wrong)
        for part in [FileFrames.word(1), FileFrames.word(UInt64(data.count)), data, Data("finished".utf8)] {
            try frames.write(part)
        }
        try file.close()
        XCTAssertThrowsError(try DiaryBackup.verify(from: archive, password: password)) { error in
            guard case JournalFailure.invalid = error else { return XCTFail("应由日记内容检查拒绝") }
        }
    }

    func testIdempotentCredentialDeletionAndFixedDiagnosticCodes() throws {
        try DeviceCredentials.checkDeletion(errSecSuccess)
        try DeviceCredentials.checkDeletion(errSecItemNotFound)
        XCTAssertThrowsError(try DeviceCredentials.checkDeletion(errSecInteractionNotAllowed))
        XCTAssertThrowsError(try DeviceCredentials.checkDeletion(errSecAuthFailed))
        XCTAssertNil(LibraryLog.category(CancellationError()))
        XCTAssertNil(LibraryLog.category(JournalFailure.busy))
        XCTAssertEqual(LibraryLog.category(JournalFailure.storage("私人正文")), "storage")
        XCTAssertEqual(LibraryLog.category(CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: "地点"])), "space")
        XCTAssertEqual(LibraryLog.category(BackupCipher.Failure.invalidData), "archive")
        XCTAssertEqual(LibraryLog.category(LibraryProtection.Failure.committed), "reopen")
    }

    func testEncryptedEnvelopeRejectsCorruptData() throws {
        let content = Data("测试文字，2026".utf8)
        let password = "暂存🌙－á"
        let sealed = try BackupCipher.seal(content, password: password)
        XCTAssertNotEqual(sealed, try BackupCipher.seal(content, password: password))
        XCTAssertNil(sealed.range(of: content))
        XCTAssertEqual(try BackupCipher.open(sealed, password: password.precomposedStringWithCanonicalMapping), content)
        XCTAssertThrowsError(try BackupCipher.seal(content, password: ""))
        XCTAssertThrowsError(try BackupCipher.open(sealed, password: "错误的密码"))
        XCTAssertThrowsError(try BackupCipher.open(Data(sealed.prefix(43)), password: password))
        for offset in [0, 10, sealed.count - 1] {
            var changed = sealed
            changed[offset] ^= 1
            XCTAssertThrowsError(try BackupCipher.open(changed, password: password))
        }
    }

    func testLockUpgradeAndRewrapKeepOneMaster() throws {
        let fixture = """
        {"kind":"sixDigits","salt":"AAECAwQFBgcICQoLDA0ODw==",
         "passwordTag":"8wZvSbVKc8E/dW3Z8fnMIv0q8ZqXzAMuutZLA7rzkFQ=",
         "recoveryTag":"Y5ba4RyByyonFPMYuTPq4BhC4v5nZwUVbK0sfvvc7pY="}
        """
        let recovery = String(repeating: "0123456789ABCDEF", count: 2)
        let old = try JSONDecoder().decode(LockCredential.self, from: Data(fixture.utf8))
        XCTAssertTrue(old.needsUpgrade)
        XCTAssertNil(try old.master(password: "012346"))
        XCTAssertNotNil(try old.master(password: "012345"))
        let key = try XCTUnwrap(old.master(recovery: recovery))
        XCTAssertEqual(key.bitCount, 256)
        XCTAssertThrowsError(try old.upgraded(master: SymmetricKey(size: .bits128)))
        let bytes = try JSONEncoder().encode(old.upgraded(master: key))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        for field in ["passwordTag", "recoveryTag"] {
            let encoded = try XCTUnwrap(fields[field] as? String)
            XCTAssertFalse(fixture.contains(encoded))
            XCTAssertEqual(Data(base64Encoded: encoded)?.count, 12 + 32 + 16)
        }
        let upgraded = try JSONDecoder().decode(LockCredential.self, from: bytes)
        XCTAssertFalse(upgraded.needsUpgrade)
        XCTAssertEqual(try upgraded.master(password: "012345"), key)
        XCTAssertEqual(try upgraded.master(recovery: recovery), key)
        XCTAssertThrowsError(try upgraded.upgraded(master: key))
        let code = RecoveryCode()
        let changed = try LockCredential(password: "654321", kind: .sixDigits, recovery: code, master: key)
        XCTAssertEqual(try changed.master(password: "654321"), key)
        XCTAssertEqual(try changed.master(recovery: code.groups.joined()), key)
        XCTAssertNil(try changed.master(recovery: recovery))
        XCTAssertNil(try changed.master(password: "012345"))
    }

    func testDamagedLockCannotYieldAMaster() throws {
        let code = RecoveryCode()
        let lock = try LockCredential(password: "012345", kind: .sixDigits, recovery: code)
        let data = try JSONEncoder().encode(lock)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        func edited(_ name: String, _ value: Any) throws -> LockCredential {
            var copy = fields
            copy[name] = value
            return try JSONDecoder().decode(LockCredential.self, from: JSONSerialization.data(withJSONObject: copy))
        }
        let recovery = code.groups.joined()
        XCTAssertNil(try edited("kind", "digits").master(recovery: recovery))
        XCTAssertNil(try edited("recoveryTag", XCTUnwrap(fields["passwordTag"])).master(recovery: recovery))
        XCTAssertThrowsError(try edited("version", 3).master(recovery: recovery))
        XCTAssertThrowsError(try edited("recoveryTag", "").master(recovery: recovery))
    }

    func testPasswordTypesAndRecoveryCode() throws {
        XCTAssertFalse(PasswordKind.sixDigits.accepts("abc123"))
        XCTAssertFalse(PasswordKind.sixDigits.accepts("12345"))
        XCTAssertTrue(PasswordKind.sixDigits.accepts("010101"))
        XCTAssertTrue(PasswordKind.digits.accepts("000000000000"))
        XCTAssertFalse(PasswordKind.digits.accepts("5.3"))
        XCTAssertFalse(PasswordKind.digits.accepts("12"))
        XCTAssertFalse(PasswordKind.phrase.accepts("短"))
        XCTAssertTrue(PasswordKind.digits.acceptsExisting("12"))
        XCTAssertTrue(PasswordKind.phrase.acceptsExisting("短"))
        XCTAssertFalse(PasswordKind.phrase.accepts("     "))
        let code = RecoveryCode()
        let phrase = "星海 2087🌒!"
        let lock = try LockCredential(password: phrase, kind: .phrase, recovery: code)
        XCTAssertNotNil(try lock.master(password: phrase))
        XCTAssertNil(try lock.master(password: " " + phrase))
        XCTAssertNotNil(try lock.master(recovery: code.groups.joined(separator: "-").lowercased()))
        XCTAssertNil(try lock.master(recovery: "0000"))
        let bytes = try JSONEncoder().encode(lock)
        XCTAssertNil(bytes.range(of: Data(phrase.utf8)))
        XCTAssertNil(bytes.range(of: Data(code.groups.joined().utf8)))
    }

    @MainActor
    func testPasswordBackoffSurvivesRestartAndExcludesFaceCancellation() async throws {
        final class Clock {
            var time = Sample.midday
            var ticks = 41_000.0
            var calls = 0
            var cancel = true
        }
        let clock = Clock()
        let storage = TestCredentials()
        let recovery = RecoveryCode()
        let old = try LockCredential(password: "012345", kind: .sixDigits, recovery: recovery)
        await storage.set(old)
        func makeLock() -> PrivacyLock {
            PrivacyLock(now: { clock.time }, elapsed: { clock.ticks }, storage: storage) {
                clock.calls += 1
                if clock.cancel { throw CancellationError() }
                return true
            }
        }
        let gate = makeLock()
        await gate.start()
        do { try await gate.unlock(password: "654321"); XCTFail() } catch is CancellationError {}
        clock.cancel = false
        for attempt in 1...3 {
            do { try await gate.unlock(password: "654321"); XCTFail() } catch LockIssue.invalidPassword {}
            XCTAssertEqual(gate.waitSeconds, attempt == 3 ? 5 : 0)
        }
        clock.time += 86400
        XCTAssertEqual(gate.waitSeconds, 5)
        let next = makeLock()
        await next.start()
        XCTAssertEqual(next.waitSeconds, 5)
        let calls = clock.calls
        do { try await next.unlock(password: "012345"); XCTFail() } catch LockIssue.waiting(5) {}
        XCTAssertEqual(clock.calls, calls)
        clock.time -= 172800
        clock.ticks += 4.9
        XCTAssertEqual(next.waitSeconds, 1)
        clock.ticks += 0.1
        do { try await next.unlock(password: "654321"); XCTFail() } catch LockIssue.invalidPassword {}
        XCTAssertEqual(next.waitSeconds, 10)
        clock.ticks += 10
        try await next.unlock(password: "012345")
        let saved = try await storage.load()
        XCTAssertNil(saved?.attempts)
        XCTAssertEqual(try saved?.master(recovery: recovery.groups.joined()), try old.master(password: "012345"))
        next.lockNow()
        do { try await next.unlock(password: "654321"); XCTFail() } catch LockIssue.invalidPassword {}
        XCTAssertEqual(next.waitSeconds, 0)
    }

    @MainActor
    func testRetryDeadlineMigrationAndBootResetAreBounded() async throws {
        final class Clock {
            var wall = Sample.midday
            var ticks = 10_000.0
        }
        let clock = Clock()
        let storage = TestCredentials()
        func restart() async -> PrivacyLock {
            let gate = PrivacyLock(now: { clock.wall }, elapsed: { clock.ticks }, storage: storage)
            await gate.start()
            XCTAssertEqual(gate.status, .locked)
            return gate
        }
        var old = try LockCredential(password: "012345", kind: .sixDigits, recovery: RecoveryCode())
        old.attempts = .init(failures: 4, until: clock.wall + 6)
        let data = try JSONEncoder().encode(old)
        await storage.set(try JSONDecoder().decode(LockCredential.self, from: data))
        let migrated = await restart()
        XCTAssertEqual(migrated.waitSeconds, 6)
        clock.wall += 86400
        clock.ticks += 2
        let fresh = await restart()
        XCTAssertEqual(fresh.waitSeconds, 4)
        old.attempts = .init(failures: 10, until: clock.wall, deadline: clock.ticks + 300)
        await storage.set(old)
        clock.ticks = 80
        let reboot = await restart()
        XCTAssertEqual(reboot.waitSeconds, 220)
        clock.ticks += 219.5
        let reopened = await restart()
        XCTAssertEqual(reopened.waitSeconds, 1)
        clock.ticks += 0.5
        XCTAssertEqual(reopened.waitSeconds, 0)
    }

    @MainActor
    func testFaceCancellationAndTemporaryLockout() {
        func failure(_ code: LAError.Code) -> Error {
            PrivacyLock.faceError(NSError(domain: LAError.errorDomain, code: code.rawValue), fallback: .faceFailed)
        }
        for code: LAError.Code in [.userCancel, .appCancel, .systemCancel] {
            XCTAssertTrue(failure(code) is CancellationError)
        }
        XCTAssertEqual(failure(.biometryLockout) as? LockIssue, .faceLocked)
        XCTAssertEqual(failure(.biometryNotEnrolled) as? LockIssue, .faceUnavailable)
        XCTAssertEqual(failure(.authenticationFailed) as? LockIssue, .faceFailed)
    }

    @MainActor
    func testBothFactorsRecoveryAndLockTiming() async throws {
        final class Face { var matches = true }
        let face = Face()
        let storage = TestCredentials()
        let gate = PrivacyLock(storage: storage, verifyFace: { face.matches })
        await gate.start()
        XCTAssertFalse(gate.enabled)
        XCTAssertEqual(gate.status, .open)
        gate.settingUp = true
        gate.deactivate()
        XCTAssertTrue(gate.covered)
        gate.activate(protectedData: true)
        let issued = try await gate.prepare(.firstSetup, password: "012345", kind: .sixDigits)
        let first = try XCTUnwrap(issued)
        do {
            try await gate.confirm("----")
            XCTFail("未核对密钥就已开启")
        } catch LockIssue.wrongGroup {}
        XCTAssertFalse(gate.enabled)
        try await gate.confirm(first.groups[first.challenge])
        XCTAssertTrue(gate.enabled)
        gate.settingUp = false
        let time = ContinuousClock.Instant.now
        gate.deactivate()
        XCTAssertTrue(gate.covered)
        gate.leave(at: time)
        gate.activate(at: time.advanced(by: .seconds(59)), protectedData: true)
        XCTAssertFalse(gate.covered)
        gate.leave(at: time)
        gate.activate(at: time.advanced(by: .seconds(60)), protectedData: true)
        XCTAssertEqual(gate.status, .locked)
        XCTAssertTrue(gate.mounted)
        let visible = UUID(), offscreen = UUID()
        var restored = 0, cleared = 0
        gate.trackMedia(visible, clear: { cleared += 1 }) {
            XCTAssertTrue(gate.covered)
            XCTAssertFalse(gate.access.locked)
            await Task.yield()
            restored += 1
        }
        gate.trackMedia(offscreen, clear: { XCTFail() }) { XCTFail("不应为离屏内容延迟解锁") }
        gate.forgetMedia(offscreen)
        face.matches = false
        do {
            try await gate.unlock(password: "012345")
            XCTFail("未通过面容就已解锁")
        } catch LockIssue.faceFailed {}
        XCTAssertEqual(gate.status, .locked)
        face.matches = true
        do {
            try await gate.unlock(password: "111111")
            XCTFail("没有核对日记密码")
        } catch LockIssue.invalidPassword {}
        XCTAssertEqual(gate.status, .locked)
        XCTAssertEqual(restored, 0)
        try await gate.unlock(password: "012345")
        XCTAssertEqual(restored, 1)
        XCTAssertFalse(gate.covered)
        gate.activate(protectedData: false)
        XCTAssertEqual(cleared, 1)
        gate.forgetMedia(visible)
        XCTAssertEqual(gate.status, .locked)
        let restarted = PrivacyLock(storage: storage, verifyFace: { true }, verifyOwner: { true })
        await restarted.start()
        XCTAssertFalse(restarted.mounted)
        XCTAssertEqual(restarted.status, .locked)
        do {
            _ = try await restarted.prepare(.recovery("wrong"), password: "222222", kind: .digits)
            XCTFail("未核对原恢复密钥")
        } catch LockIssue.invalidKey {}
        let next = try await restarted.prepare(
            .recovery(first.groups.joined()), password: "测试 + 123", kind: .phrase
        )
        XCTAssertNil(next)
        XCTAssertTrue(restarted.mounted)
        let credential = try await storage.load()
        XCTAssertEqual(try XCTUnwrap(credential).master(recovery: first.groups.joined()),
                       try XCTUnwrap(credential).master(password: "测试 + 123"))
        try await restarted.disable(password: "测试 + 123")
        XCTAssertFalse(restarted.enabled)
    }

    @MainActor
    func testProtectedDataTransitionRevokesShortBackgroundSession() async throws {
        let storage = TestCredentials()
        let item = try LockCredential(password: "123456", kind: .sixDigits, recovery: RecoveryCode())
        await storage.set(item)
        let gate = PrivacyLock(storage: storage, verifyFace: { true })
        await gate.start()
        try await gate.unlock(password: "123456")
        let start = ContinuousClock.Instant.now
        let back = start.advanced(by: .seconds(30))
        gate.leave(at: start)
        gate.checkReturn(at: back, protectedData: true)
        XCTAssertTrue(gate.covered)
        gate.activate(at: back, protectedData: true)
        XCTAssertFalse(gate.covered)

        // Only the return notification survived suspension.
        gate.leave(at: start)
        gate.protectedDataReturned(active: false)
        gate.activate(at: back, protectedData: true)
        XCTAssertEqual(gate.status, .locked)
        XCTAssertTrue(gate.mounted)
        try await gate.unlock(password: "123456")

        // File access was still unavailable when UIKit began bringing the scene forward.
        gate.leave(at: start)
        gate.checkReturn(at: back, protectedData: false)
        gate.activate(at: back, protectedData: true)
        XCTAssertEqual(gate.status, .locked)
        try await gate.unlock(password: "123456")

        gate.leave(at: start, protectedData: false)
        XCTAssertEqual(gate.status, .locked)
        gate.activate(at: back, protectedData: false)
        XCTAssertTrue(gate.concealed)
        gate.protectedDataReturned(active: true)
        XCTAssertFalse(gate.concealed)
        XCTAssertEqual(gate.status, .locked)
    }

    @MainActor
    func testKeychainReadFailureDoesNotOpenTheDiary() async {
        let storage = TestCredentials()
        await storage.breakAccess()
        let gate = PrivacyLock(storage: storage, verifyFace: { true })
        await gate.start()
        XCTAssertEqual(gate.status, .unavailable)
        XCTAssertTrue(gate.covered)
        XCTAssertFalse(gate.mounted)
    }

    @MainActor
    func testInterruptedAuthenticationCannotUnlock() async throws {
        final class Interrupt { weak var gate: PrivacyLock? }
        let storage = TestCredentials()
        let interrupted = Interrupt()
        let item = try LockCredential(password: "123456", kind: .sixDigits, recovery: RecoveryCode())
        await storage.set(item)
        let gate = PrivacyLock(storage: storage) {
            interrupted.gate?.lockNow()
            return true
        }
        interrupted.gate = gate
        await gate.start()
        do {
            try await gate.unlock(password: "123456")
            XCTFail("已中断的面容认证不能继续用于解锁")
        } catch LockIssue.expired {}
        XCTAssertFalse(gate.mounted)
        XCTAssertEqual(gate.status, .locked)
    }

    @MainActor
    func testInterruptedReviewReplacesOnlyCommittedWritingPage() async throws {
        final class WritingPage: LockPresentation {
            var commit: () throws -> Void = { throw CocoaError(.fileWriteOutOfSpace) }
            var retired = false

            func commitBeforeReview() async throws {
                try commit()
                retired = true
            }

            func concealForLock() {}
            func restoreSkyHistory() async {}
            func prepareReview(_ target: PrivacyLock.Review, validate: () throws -> Void) async throws -> Bool { false }
        }

        let storage = TestCredentials()
        await storage.set(try LockCredential(password: "123456", kind: .sixDigits, recovery: RecoveryCode()))
        let gate = PrivacyLock(storage: storage, verifyFace: { true })
        await gate.start()
        let page = WritingPage()
        gate.capture = page
        let cycle = gate.lockCycle
        gate.requestReview(.overview)
        do {
            try await gate.unlock(password: "123456")
            XCTFail("交稿失败时应保留原来的书写页")
        } catch CocoaError.fileWriteOutOfSpace {}
        gate.cancelReview()
        XCTAssertFalse(page.retired)
        XCTAssertEqual(gate.lockCycle, cycle)

        let time = ContinuousClock.Instant.now
        page.commit = { gate.leave(at: time) }
        gate.requestReview(.overview)
        do {
            try await gate.unlock(password: "123456")
            XCTFail("交稿期间切到后台，原来的认证已经失效")
        } catch LockIssue.expired {}
        gate.activate(at: time.advanced(by: .seconds(1)), protectedData: true)
        gate.cancelReview()
        XCTAssertTrue(page.retired)
        XCTAssertEqual(gate.status, .locked)
        XCTAssertTrue(gate.access.locked)
        XCTAssertEqual(gate.lockCycle, cycle + 1)
    }

    @MainActor
    func testUpgradeDoesNotAdoptAnOldSyncGrantOrChangeLocalEntries() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let file = MediaFile(name: "本机原件.png")
        let bytes = Data([8, 7, 6])
        try store.media.save(bytes, as: file)
        var note = Sample.note("原文保留")
        note.blocks.append(DiaryBlock(kind: .photo, text: "图注", assets: [file]))
        let entry = try await Sample.write(store, [note], mode: .seal)
        let db = try JournalDatabase(folder: root)
        struct PriorGrant: Codable, Equatable {
            let account: String
            let installation: UUID
            let enabled: Bool
            let format: Int
        }
        let grant = PriorGrant(account: "former", installation: UUID(), enabled: true, format: 2)
        try db.setMetadata("sync.v2", grant)
        try db.setMetadata("sync", grant)
        let reopened = try JournalStore(folder: root)
        let sync = FolderSync(store: reopened)
        sync.active = true
        await sync.update(manual: false) { XCTFail("升级不应发起合并") }
        let plan = try await reopened.agreement()
        XCTAssertNil(plan)
        XCTAssertFalse(sync.enabled)
        XCTAssertNil(sync.pairing)
        XCTAssertNil(sync.lastCheck)
        XCTAssertEqual(try db.metadata("sync.v2", as: PriorGrant.self), grant)
        XCTAssertEqual(try db.query("SELECT 1 FROM sqlite_master WHERE name='folder_pages'"), 0)
        let original = try await reopened.entry(entry.day)
        XCTAssertEqual(original, entry)
        XCTAssertEqual(try reopened.media.load(file), bytes)
    }
}
