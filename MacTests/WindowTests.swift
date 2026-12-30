import AudioToolbox
import AVFAudio
import CryptoKit
import DiaryDomain
import Observation
import SwiftUI
import XCTest
@testable import DiaryMac

private actor ClosedKeychain: CredentialStorage {
    func load() -> LockCredential? { nil }
    func set(_ credential: LockCredential?) throws { throw LockIssue.unavailable }
}

private actor MemoryCredentials: CredentialStorage {
    private var value: LockCredential?
    private var beforeRead: (@MainActor @Sendable () -> Void)?
    init(minutes: Int?, recovery: RecoveryCode = RecoveryCode()) throws {
        var record = try LockCredential(password: "654321", kind: .sixDigits, recovery: recovery)
        record.options = LockOptions(method: .password, minutes: minutes)
        value = record
    }
    func onNextRead(_ action: @escaping @MainActor @Sendable () -> Void) { beforeRead = action }
    func load() -> LockCredential? {
        if let beforeRead {
            self.beforeRead = nil
            DispatchQueue.main.sync { beforeRead() }
        }
        return value
    }
    func set(_ credential: LockCredential?) { value = credential }
}

@MainActor
final class WindowTests: XCTestCase {
    func testMacKeychainAccessNeedsReadableSigningEntitlements() {
        XCTAssertEqual(MacKeychainAccess(entitlements: nil), .unknown)
        XCTAssertEqual(MacKeychainAccess(entitlements: ["keychain-access-groups": "invalid"]), .unknown)
        XCTAssertEqual(MacKeychainAccess(entitlements: ["com.apple.application-identifier": ""]), .unknown)
        XCTAssertEqual(MacKeychainAccess(entitlements: [:]), .missing)
        XCTAssertEqual(MacKeychainAccess(entitlements: ["keychain-access-groups": ["sample.group"]]), .granted)
        XCTAssertEqual(MacKeychainAccess(entitlements: ["com.apple.application-identifier": "sample.app"]), .granted)
    }

    func testQuickUnlockNeedsBothBiometryAndKeychainAccess() {
        let noTouch = UnlockMethods(biometry: false, quickAccess: true)
        XCTAssertEqual(noTouch.suggested, .password)
        XCTAssertEqual(noTouch.choices(keeping: nil), [.password])
        XCTAssertEqual(noTouch.choices(keeping: .both), [.password, .both])
        let noGroup = UnlockMethods(biometry: true, quickAccess: false)
        XCTAssertEqual(noGroup.suggested, .password)
        XCTAssertEqual(noGroup.choices(keeping: nil), [.password, .both])
        XCTAssertEqual(noGroup.choices(keeping: .face), UnlockMethod.allCases)
        XCTAssertFalse(noGroup.allows(.face))
        let ready = UnlockMethods(biometry: true, quickAccess: true)
        XCTAssertEqual(ready.suggested, .face)
        XCTAssertEqual(ready.choices(keeping: nil), UnlockMethod.allCases)
    }

    func testFailedQuickAuthorizationKeepsTheOriginalLock() async throws {
        actor Keys: FaceKeyStore {
            let accessIssue: LockIssue?
            var saved: (UUID, SymmetricKey)?
            init(_ issue: LockIssue? = nil) { accessIssue = issue }
            func add(_ key: SymmetricKey, for id: UUID) throws {
                guard saved == nil else { throw LockIssue.quickSaveFailed }
                saved = (id, key)
            }
            func read(_ id: UUID) throws -> SymmetricKey {
                guard let saved, saved.0 == id else { throw LockIssue.faceChanged }
                return saved.1
            }
            func remove(_ id: UUID) { if saved?.0 == id { saved = nil } }
        }
        let code = RecoveryCode(), storage = try MemoryCredentials(minutes: 1, recovery: code)
        let keys = Keys()
        let lock = PrivacyLock(storage: storage, faceKeys: keys, verifyFace: { true })
        await lock.start()
        try await lock.unlock(password: "654321")
        let master = try lock.access.read()
        try await lock.configure(.init(method: .face), password: "654321")
        let original = await storage.load()
        do { try await lock.configure(lock.options, password: "654321", renew: true); XCTFail() }
        catch LockIssue.quickSaveFailed {}
        let retained = await storage.load()
        XCTAssertEqual(retained, original)
        lock.lockNow()
        try await lock.unlockWithFace()
        XCTAssertEqual(try lock.access.read(), master)

        let limited = PrivacyLock(storage: storage, faceKeys: Keys(.quickPermission),
                                  verifyFace: { XCTFail(); return false }, verifyOwner: { true })
        await limited.start()
        do { try await limited.unlockWithFace(); XCTFail() } catch LockIssue.quickPermission {}
        try await limited.unlock(password: "654321")
        try await limited.configure(.init(method: .face, minutes: 15), password: "654321")
        let changed = await storage.load()
        XCTAssertEqual(changed?.faceGrant, original?.faceGrant)
        XCTAssertEqual(changed?.policy, .init(method: .face, minutes: 15))
        do { try await limited.configure(limited.options, password: "654321", renew: true); XCTFail() }
        catch LockIssue.quickPermission {}
        limited.lockNow()
        try await limited.unlock(recovery: code.compact)
        XCTAssertEqual(try limited.access.read(), master)
        try await limited.configure(.init(method: .password), password: "654321")
        XCTAssertEqual(limited.options.method, .password)
    }

    func testUnitHostStartsWithoutTheDesktopApp() {
        XCTAssertEqual(DiaryMain.launch, .unitTests)
        let args = ["-DiaryUI", "-DiaryLibrary", UUID().uuidString]
        XCTAssertEqual(DiaryMain.destination(arguments: args, environment: [:], xctestLoaded: false), .application)
        XCTAssertEqual(DiaryMain.destination(arguments: args, environment: [:], xctestLoaded: true), .unitTests)
        XCTAssertEqual(DiaryMain.destination(arguments: [], environment: ["XCTestBundlePath": "/tmp/Sample.xctest"],
                                             xctestLoaded: false), .unitTests)
    }

    #if DIARY_MAC_LOCAL_KEYCHAIN
    func testTrialLockCredentialSurvivesReopen() async throws {
        guard Bundle.main.bundleIdentifier == "com.example.Cijianji.checks.mac" else {
            return XCTFail("需要隔离测试标识")
        }
        let device = DeviceCredentials()
        guard try await device.load() == nil else { return XCTFail("测试凭据应为空") }
        let code = RecoveryCode()
        let record = try LockCredential(password: "654321", kind: .sixDigits, recovery: code)
        try await device.set(record)
        do {
            let saved = try await DeviceCredentials().load()
            let restored = try XCTUnwrap(saved)
            XCTAssertNotNil(try restored.master(recovery: code.compact))
        } catch {
            try? await device.set(nil)
            throw error
        }
        try await device.set(nil)
    }
    #endif

    func testDraggingWindowEdgesLeavesTheOppositeEdgeAndPageInPlace() throws {
        let window = NSWindow(contentRect: CGRect(x: 130, y: 120, width: 720, height: 530),
                             styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let book = DesktopBook()
        let page = Button("写下此刻") {}
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .modifier(DesktopWindowFrame(book: book))
            .environment(\.accessibilityEnabled, true)
        let root = NSHostingView(rootView: page)
        window.contentView = root
        window.minSize = CGSize(width: 410, height: 460)
        window.setFrame(CGRect(x: 130, y: 120, width: 720, height: 530), display: true)
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.delegate is DesktopHost.Host)
        XCTAssertTrue(book.window === window)
        let start = window.frame
        let w = start.width, h = start.height
        func event(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1))
        }
        let parent = try XCTUnwrap(root.superview)
        let center = window.convertPoint(toScreen: CGPoint(x: w/2, y: h/2))
        let button = root.accessibilityHitTest(center) as AnyObject?
        XCTAssertEqual(button?.accessibilityRole?(), .button)
        // Exercise the content layer. AppKit owns the system frame and the close button.
        for x in [6, w/2, w-6] {
            for y in [6, h/2, h-6] where x != w/2 || y != h/2 {
                let p = CGPoint(x: x, y: y)
                root.layoutSubtreeIfNeeded()
                let hit = root.hitTest(parent.convert(p, from: nil))
                let handle = try XCTUnwrap(hit as? DesktopWindowFrame.Handle)
                handle.mouseDown(with: try event(.leftMouseDown, p))
                let target = CGPoint(x: x + (x < w/2 ? 40 : -40), y: y + (y < h/2 ? 25 : -25))
                handle.mouseDragged(with: try event(.leftMouseDragged, target))
                handle.mouseUp(with: try event(.leftMouseUp, target))
                XCTAssertEqual(window.frame.minX, start.minX + (x < w/2 ? 40 : 0))
                XCTAssertEqual(window.frame.maxX, start.maxX - (x > w/2 ? 40 : 0))
                XCTAssertEqual(window.frame.minY, start.minY + (y < h/2 ? 25 : 0))
                XCTAssertEqual(window.frame.maxY, start.maxY - (y > h/2 ? 25 : 0))
                window.setFrame(start, display: false)
            }
        }
    }

    private func isolatedRoot() throws -> URL {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    func testStaleLockScreenCannotEncryptAgainAfterAnotherInstanceDisablesTheLock() async throws {
        let root = try isolatedRoot().appending(path: "Notebook")
        let credentials = try MemoryCredentials(minutes: 0)
        let day = WritingWindow().today
        let waiting = DesktopLibrary(root: root, lock: PrivacyLock(storage: credentials))
        let authenticated = DesktopLibrary(root: root, lock: PrivacyLock(storage: credentials))
        let desk = DesktopLibrary(root: root, lock: PrivacyLock(storage: credentials))
        do {
            let owner = DesktopLibrary(root: root, lock: PrivacyLock(storage: credentials))
            await owner.lock.start()
            try await owner.lock.unlock(password: "654321")
            await owner.open()
            let store = try XCTUnwrap(owner.store)
            let ticket = try await store.begin(day)
            let part = Passage(beganAt: .now, blocks: [DiaryBlock(text: "关闭应用锁之前")])
            _ = try await store.save([part], in: ticket, revision: 1, mode: .finish)

            // Leave the second instance at its original password prompt.
            await waiting.lock.start()
            await desk.lock.start()
            await authenticated.lock.start()
            try await authenticated.lock.unlock(password: "654321")
            XCTAssertEqual(waiting.lock.status, .locked)
            try await owner.lock.disable(password: "654321")
        }
        let removed = await credentials.load()
        XCTAssertNil(removed)
        let key = try XCTUnwrap(desk.lock.writingKey)
        do {
            _ = try await desk.lock.beginWriting(at: root, key: key)
            XCTFail("不能用已经撤销的凭据暂存")
        } catch LockIssue.expired {}
        await authenticated.open()
        XCTAssertFalse(authenticated.interrupted)
        XCTAssertNil(authenticated.store)
        do { try await waiting.lock.unlock(password: "654321") }
        catch LockIssue.expired, LockIssue.unavailable {}
        await waiting.open()
        XCTAssertFalse(waiting.interrupted, "另一实例已经关锁，不能当作加锁中断")
        if waiting.interrupted { await waiting.resolve(encrypt: true) }
        XCTAssertNotNil(waiting.store)

        let restarted = DesktopLibrary(root: root, lock: PrivacyLock(storage: credentials))
        await restarted.lock.start()
        XCTAssertFalse(restarted.lock.enabled)
        await restarted.open()
        let reopened = try XCTUnwrap(restarted.store, restarted.failure ?? "")
        let saved = try await reopened.entry(day)
        XCTAssertEqual(saved?.passages.first?.plainText, "关闭应用锁之前")
    }

    func testPasswordResetCannotRestoreCredentialsFromAnEarlierLock() async throws {
        let root = try isolatedRoot().appending(path: "Notebook")
        let code = RecoveryCode(), credentials = try MemoryCredentials(minutes: 0, recovery: code)
        func instance() -> DesktopLibrary {
            DesktopLibrary(root: root, lock: PrivacyLock(storage: credentials, verifyOwner: { true }))
        }
        let waiting = instance(), day = WritingWindow().today
        let part = Passage(beganAt: .now, blocks: [DiaryBlock(text: "仍能打开原稿")])
        do {
            let owner = instance()
            await owner.lock.start()
            try await owner.lock.unlock(password: "654321")
            await owner.open()
            let store = try XCTUnwrap(owner.store)
            let ticket = try await store.begin(day)
            _ = try await store.save([part], in: ticket, revision: 1, mode: .finish)
            await waiting.lock.start()
            try await owner.lock.disable(password: "654321")
            let card = try await owner.lock.prepare(.firstSetup, password: "112233", kind: .sixDigits,
                                                    using: code.compact, settings: .init(method: .password))
            XCTAssertNil(card)
        }
        let current = await credentials.load()
        do {
            _ = try await waiting.lock.prepare(.recovery(code.compact), password: "111222", kind: .sixDigits)
            XCTFail("旧锁屏不能重设新库的密码")
        } catch LockIssue.expired {}
        let after = await credentials.load()
        guard current == after else { return XCTFail("旧实例覆盖了当前凭据") }
        let owner = instance()
        await owner.lock.start()
        _ = try await owner.lock.prepare(.recovery(code.compact), password: "445566", kind: .sixDigits)
        await owner.open()
        XCTAssertNotNil(owner.store)
        let pending = try await owner.lock.prepare(.password("445566"), password: "445566",
                                                   kind: .sixDigits, replacing: true)
        let challenge = try XCTUnwrap(pending)
        let changed = instance()
        await changed.lock.start()
        _ = try await changed.lock.prepare(.recovery(code.compact), password: "334455", kind: .sixDigits)
        do {
            try await owner.lock.confirm(challenge.groups[challenge.challenge])
            XCTFail("核对恢复卡期间更新的密码不能被旧凭据覆盖")
        } catch LockIssue.expired {}
        let restarted = instance()
        await restarted.lock.start()
        try await restarted.lock.unlock(password: "334455")
        await restarted.open()
        let saved = try await restarted.store?.entry(day)
        XCTAssertEqual(saved?.passages.map(\.id), [part.id])
        XCTAssertEqual(saved?.passages.first?.plainText, part.plainText)
    }

    func testCommittedRecoveryLeavesTheInterruptedPanelEvenWhenCleanupFails() async throws {
        let root = try isolatedRoot().appending(path: "Notebook")
        let photo = MediaFile(name: "原图.jpg"), bytes = Data([2, 7, 5])
        let day = WritingWindow().today
        do {
            let plain = try JournalStore(folder: root)
            try plain.media.save(bytes, as: photo)
            let ticket = try await plain.begin(day)
            let part = Passage(beganAt: .now, blocks: [DiaryBlock(kind: .photo, assets: [photo])])
            _ = try await plain.save([part], in: ticket, revision: 1, mode: .finish)
        }
        let credentials = try MemoryCredentials(minutes: 0)
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: credentials))
        let other = DesktopLibrary(root: root, lock: PrivacyLock(storage: credentials))
        for instance in [library, other] {
            await instance.lock.start()
            try await instance.lock.unlock(password: "654321")
            await instance.open()
            XCTAssertTrue(instance.interrupted)
        }
        // Copying can read the original, but retiring it after the swap must fail.
        let fm = FileManager.default, media = root.appending(path: "Media")
        let old = LibraryProtection.workArea(root).appending(path: "Enabling/Media")
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: media.path)
        defer {
            for url in [old, media] where fm.fileExists(atPath: url.path) {
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            }
        }
        await library.resolve(encrypt: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: old.path)
        XCTAssertFalse(library.interrupted)
        XCTAssertEqual(library.lock.status, .locked)
        await other.open()
        XCTAssertFalse(other.interrupted)
        XCTAssertNotNil(other.store)
        try await library.lock.unlock(password: "654321")
        await library.open()
        let reopened = try XCTUnwrap(library.store)
        let entry = try await reopened.entry(day)
        XCTAssertEqual(entry?.media, [photo])
        XCTAssertEqual(try reopened.media.load(photo), bytes)
    }

    func testFailedSetupRollbackReopensTheLibraryOnlyAfterRecovery() async throws {
        actor InterruptedSetup: CredentialStorage {
            var value: LockCredential?
            func load() -> LockCredential? { value }
            func set(_ credential: LockCredential?) throws {
                guard let credential else { throw LockIssue.unavailable }
                value = credential
                // Interrupt after persistence, before the directory exchange.
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let lock = PrivacyLock(storage: InterruptedSetup())
        let library = DesktopLibrary(root: try isolatedRoot().appending(path: "Notebook"), lock: lock)
        await lock.start()
        await library.open()
        let day = WritingWindow().today
        do {
            let original = try XCTUnwrap(library.store)
            let ticket = try await original.begin(day)
            let part = Passage(beganAt: .now, blocks: [DiaryBlock(text: "中断前的原稿")])
            _ = try await original.save([part], in: ticket, revision: 1, mode: .finish)
        }
        let issued = try await lock.prepare(.firstSetup, password: "654321", kind: .sixDigits,
                                            settings: LockOptions(method: .password))
        let card = try XCTUnwrap(issued)
        do {
            try await Task { try await lock.confirm(card.groups[card.challenge]) }.value
            XCTFail("撤回凭据失败后应要求重新认证")
        } catch LockIssue.unavailable {}
        XCTAssertEqual(lock.status, .locked)
        XCTAssertNil(lock.store)
        try await lock.unlock(password: "654321")
        XCTAssertNil(library.store)
        await library.open()
        XCTAssertNil(library.sync)
        guard library.interrupted else { return XCTFail("须先处理未完成的加锁") }
        await library.resolve(encrypt: true)
        try await waitForPage { library.store != nil }
        let reopened = try XCTUnwrap(library.store, library.failure ?? "")
        XCTAssertTrue(lock.store === reopened && lock.notebook === library)
        let entry = try await reopened.entry(day)
        XCTAssertEqual(entry?.passages.first?.plainText, "中断前的原稿")
    }

    func testReactivationRefreshesCommittedPagesWithoutAnotherFolderBatch() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: nil))
        let library = DesktopLibrary(root: try isolatedRoot(), lock: lock)
        let a = DesktopBook(), b = DesktopBook()
        library.attach(a)
        library.attach(b)
        defer { library.detach(a); library.detach(b) }
        await lock.start()
        try await lock.unlock(password: "654321")
        await library.open()
        let store = try XCTUnwrap(library.store), day = WritingWindow().today
        let part = Passage(beganAt: .now, blocks: [DiaryBlock(text: "旧稿")])
        func write(_ text: String) async throws {
            let ticket = try await store.begin(day)
            var next = part
            next.blocks[0].text = text
            _ = try await store.save([next], in: ticket, revision: 1, mode: .finish)
        }
        try await write("旧稿")
        await library.refresh()
        a.read(day, in: store)
        b.pin(day, in: store)
        try await waitForPage { a.page != nil && b.reference != nil }

        // The commit succeeded but the main-actor notification was skipped.
        try await write("后台合入")
        library.deactivate()
        library.activate()
        try await waitForPage {
            a.page?.passages.first?.plainText == "后台合入" && b.reference?.passages.first?.plainText == "后台合入"
        }
        try await write("解锁后可见")
        library.deactivate()
        library.activate()
        lock.lockNow()
        await Task.yield()
        XCTAssertTrue(lock.covered)
        XCTAssertEqual(a.page?.passages.first?.plainText, "后台合入")
        try await lock.unlock(password: "654321")
        XCTAssertEqual(a.page?.passages.first?.plainText, "解锁后可见")
        XCTAssertEqual(b.reference, a.page)
    }

    func testResourceRecoveryUsesOneActiveLibraryAndRespectsDeactivation() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let a = DesktopBook(), b = DesktopBook()
        library.attach(a)
        library.attach(b)
        defer { library.detach(a); library.detach(b) }
        library.updateResources(.init(lowPower: true, thermal: .nominal))
        await library.open()
        let sync = try XCTUnwrap(library.sync)
        try await waitForPage { !sync.needsCheck && !sync.running }
        XCTAssertTrue(sync.active && sync.limited)
        library.updateResources(.init(lowPower: false, thermal: .serious))
        XCTAssertTrue(sync.limited)
        library.updateResources(.init(lowPower: false, thermal: .nominal, memoryPressure: true))
        XCTAssertTrue(sync.limited)

        let store = try XCTUnwrap(library.store)
        let probe = try JournalDatabase(folder: library.root)
        let day = WritingWindow().today
        try probe.put(JournalEntry(day: day, passages: [Passage(beganAt: .now, blocks: [DiaryBlock(text: "待索引")])]))
        try probe.execute("DELETE FROM search_media; DELETE FROM day_info")
        let vault = MediaVault(directory: store.media.directory)
        let orphan = MediaFile(name: "无人引用.png")
        try vault.save(Data([1]), as: orphan)
        vault.endEditing()
        await store.beginTransfer()
        library.maintain()
        library.updateResources(.init(lowPower: false, thermal: .fair))
        XCTAssertTrue(sync.needsCheck && !sync.limited)
        try await waitForPage { !sync.needsCheck && !sync.running }
        XCTAssertNil(try probe.mediaReferences())
        XCTAssertEqual(try vault.load(orphan), Data([1]))
        library.updateResources(.init(lowPower: false, thermal: .fair))
        XCTAssertFalse(sync.needsCheck)
        await store.endTransfer()
        try await waitForPage { (try? vault.isMissing(orphan.fileName)) == true }
        XCTAssertEqual(try probe.query("SELECT 1 FROM search_media WHERE day=?", key: day.description), 1)
        library.updateResources(.init(lowPower: false, thermal: .critical))
        library.deactivate()
        library.updateResources(.init(lowPower: false, thermal: .nominal))
        XCTAssertFalse(sync.needsCheck || sync.active || sync.limited)
        library.activate()
        XCTAssertTrue(sync.active && sync.needsCheck)
        try await waitForPage { !sync.needsCheck && !sync.running }
    }

    func testLockedWritingReviewsOnlyThisVisitAndRetiresItOnCloseOrUnlock() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: 0))
        let library = DesktopLibrary(root: try isolatedRoot().appending(path: "Notebook"), lock: lock)
        let book = DesktopBook(), other = DesktopBook()
        library.attach(book)
        library.attach(other)
        await lock.start()
        try await lock.unlock(password: "654321")
        await library.open()
        let main = try XCTUnwrap(library.store)
        let day = WritingWindow().preferred
        let old = try await start(book, in: library, day: day)
        book.edit(old) { $0.blocks[0].text = "以前的文字" }
        try await book.finish()
        book.pin(day, in: main)
        lock.lockNow()
        XCTAssertEqual(lock.status, .locked)
        XCTAssertTrue(main.media.session.locked)

        func write(_ line: String) async throws -> JournalStore {
            book.compose(in: library, locked: true)
            try await waitForPage { !book.busy }
            let desk = try XCTUnwrap(book.desk, book.notice ?? "")
            XCTAssertTrue(book.passages.allSatisfy(\.isEmpty))
            let id = try XCTUnwrap(book.passages.last?.id)
            book.edit(id) { $0.blocks[0].text = line }
            try await book.finish()
            XCTAssertFalse(book.editing || book.comparing)
            XCTAssertTrue(book.desk === desk)
            XCTAssertTrue(library.writer === book)
            XCTAssertEqual(book.deskPage?.passages.map(\.plainText), [line])
            return desk
        }
        let first = try await write("本次草稿")
        book.searchHistory()
        book.pin(day, in: main)
        book.present(.library)
        book.read(day, in: main)
        other.compose(in: library, locked: true)
        XCTAssertFalse(book.searching || other.busy)
        XCTAssertNil(book.sheet)
        XCTAssertNil(other.desk)
        book.compose(in: library, day: day, locked: true)
        try await waitForPage { !book.busy }
        XCTAssertTrue(book.desk === first)
        let own = try XCTUnwrap(book.passages.first)
        XCTAssertEqual(own.plainText, "本次草稿")
        book.edit(own.id) { $0.blocks[0].text = "本次写完" }
        try await book.finish()
        let closed = await book.saveForClose()
        XCTAssertTrue(closed && first.media.session.locked && main.media.session.locked)
        XCTAssertNil(book.deskPage)
        XCTAssertNil(library.writer)
        let second = try await write("下一次")
        XCTAssertFalse(first === second)
        try await lock.unlock(password: "654321")
        XCTAssertNil(book.desk)
        XCTAssertTrue(second.media.session.locked)
        await library.open()
        let restored = try await main.entry(day)
        XCTAssertEqual(restored?.passages.map(\.plainText), ["以前的文字", "本次写完", "下一次"])
        XCTAssertEqual(lock.status, .open)
    }

    func testRelockingEndsOnlyThePreviousVisitAndMergesItsDraftAndRecordingOnce() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: 0))
        let library = DesktopLibrary(root: try isolatedRoot().appending(path: "Notebook"), lock: lock)
        let writer = DesktopBook(), other = DesktopBook()
        library.attach(writer)
        library.attach(other)
        defer { library.detach(writer); library.detach(other) }
        await lock.start()
        try await lock.unlock(password: "654321")
        lock.lockNow()
        writer.compose(in: library, locked: true)
        try await waitForPage { !writer.busy }
        let first = try XCTUnwrap(writer.currentDesk)
        let day = try XCTUnwrap(writer.session?.day)
        let part = try XCTUnwrap(writer.passages.first)
        writer.edit(part.id) { $0.blocks[0].text = "第一次" }
        try await writer.finish()
        XCTAssertEqual(writer.deskPage?.passages.first?.plainText, "第一次")
        library.deactivate()
        library.activate()
        try await waitForPage { !lock.concealed && library.writer == nil }
        XCTAssertEqual(lock.status, .locked)
        XCTAssertNil(writer.currentDesk)
        XCTAssertNil(writer.deskPage)
        XCTAssertTrue(first.media.session.locked)

        other.compose(in: library, day: day, locked: true)
        try await waitForPage { !other.busy }
        let desk = try XCTUnwrap(other.currentDesk)
        XCTAssertFalse(desk === first)
        XCTAssertTrue(other.passages.allSatisfy(\.isEmpty))
        let sample = try XCTUnwrap(other.deskPage)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 520, height: 540),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let page = NSHostingView(rootView: DesktopSpread(book: other, store: desk, entry: sample, active: true))
        window.contentView = page
        defer { window.contentView = nil }
        page.layoutSubtreeIfNeeded()
        await Task.yield()
        let field = try XCTUnwrap(text(in: page))
        XCTAssertTrue(window.makeFirstResponder(field))
        field.setMarkedText("第二次", selectedRange: NSRange(location: 3, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(field.hasMarkedText())
        // A published recording whose editor callback did not run is still a pending receipt.
        let draft = try RecordingDraft(store: desk, day: day)
        let file = draft.file(duration: 1)
        let bytes = Data(repeating: 0, count: 4096)
        try bytes.write(to: draft.input)
        try await draft.commit(file, to: desk.media)
        library.deactivate()
        library.deactivate(protected: false)
        library.activate()
        try await waitForPage { !lock.concealed }
        XCTAssertNil(other.currentDesk)
        XCTAssertNil(other.deskPage)
        try await lock.unlock(password: "654321")
        XCTAssertTrue(desk.media.session.locked)
        await library.open()
        await library.open()
        let saved = try await library.store?.entry(day)
        XCTAssertEqual(saved?.passages.map(\.plainText).filter { !$0.isEmpty }.sorted(), ["第一次", "第二次"])
        XCTAssertEqual(saved?.media, [file])
        XCTAssertEqual(try library.store?.media.load(file), bytes)
        XCTAssertTrue(try WritingInbox.pending(library.root).isEmpty)
    }

    func testSavedVisitRetiresWhenRelockingInterruptsItsPreview() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: 0))
        let (library, book, main) = try await protectedWindow(lock)
        defer { library.detach(book) }
        lock.lockNow()
        book.compose(in: library, locked: true)
        try await waitForPage { !book.busy }
        let desk = try XCTUnwrap(book.currentDesk)
        let day = try XCTUnwrap(book.session?.day)
        let file = MediaFile(name: "檐下.png", width: 7, height: 5)
        let bytes = try samplePNG()
        try desk.media.save(bytes, as: file)
        book.edit(try XCTUnwrap(book.passages.first?.id)) { $0.blocks = [DiaryBlock(kind: .photo, assets: [file])] }
        await book.flush()
        let saved = await desk.session?.entry
        XCTAssertEqual(saved?.media, [file])
        try await DesktopFirstScreen.$beforeDecode.withValue({ _ in
            lock.lockNow()
            XCTAssertNil(book.currentDesk)
            throw JournalFailure.unavailableMedia
        }) {
            try await book.finish()
        }
        XCTAssertNil(library.writer)
        XCTAssertTrue(desk.media.session.locked)
        try await lock.unlock(password: "654321")
        await library.open()
        let merged = try await main.entry(day)
        XCTAssertEqual(merged?.media, [file])
        XCTAssertEqual(try main.media.load(file), bytes)
    }

    func testShortCoverKeepsTheDeskButFailedRetirementStaysHiddenUntilRetry() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: nil))
        let library = DesktopLibrary(root: try isolatedRoot().appending(path: "Notebook"), lock: lock)
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await lock.start()
        try await lock.unlock(password: "654321")
        lock.lockNow()
        book.compose(in: library, locked: true)
        try await waitForPage { !book.busy }
        let desk = try XCTUnwrap(book.currentDesk)
        let day = try XCTUnwrap(book.session?.day)
        library.deactivate()
        library.activate()
        try await waitForPage { !lock.concealed }
        XCTAssertTrue(book.currentDesk === desk)

        let id = try XCTUnwrap(book.passages.first?.id)
        let fm = FileManager.default
        let folder = await desk.folder
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let obstruction = folder.appending(path: "Passages", directoryHint: .isDirectory)
        try fm.createDirectory(at: obstruction, withIntermediateDirectories: false)
        book.edit(id) { $0.blocks[0].text = "未存的字" }
        lock.lockNow()
        XCTAssertNil(book.currentDesk)
        XCTAssertNil(book.deskPage)
        do { try await book.commitForClose(); XCTFail() } catch {}
        XCTAssertTrue(book.editing && library.writer === book)
        XCTAssertEqual(book.passages.first?.plainText, "未存的字")
        try fm.removeItem(at: obstruction)
        await book.flush()
        try await waitForPage { library.writer == nil }
        XCTAssertEqual(lock.status, .locked)
        book.compose(in: library, locked: true)
        try await waitForPage { !book.busy }
        XCTAssertNotNil(book.currentDesk)
        XCTAssertTrue(book.passages.allSatisfy(\.isEmpty))
        try await lock.unlock(password: "654321")
        await library.open()
        let restored = try await library.store?.entry(day)
        XCTAssertEqual(restored?.passages.map(\.plainText), ["未存的字"])
        XCTAssertNil(library.writer)
    }

    func testVisitOpeningAndPhotoArrivalCannotOutliveTheirAuthorization() async throws {
        let book = DesktopBook(), other = DesktopBook()
        let code = RecoveryCode()
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: nil, recovery: code), verifyOwner: {
            // Keep the second window authenticating until the pending opening returns.
            try await self.waitForPage { !book.busy }
            XCTAssertNil(book.currentDesk)
            XCTAssertFalse(book.editing)
            return true
        })
        let library = DesktopLibrary(root: try isolatedRoot().appending(path: "Notebook"), lock: lock)
        library.attach(book)
        library.attach(other)
        defer { library.detach(book); library.detach(other) }
        await lock.start()
        try await lock.unlock(password: "654321")
        lock.lockNow()
        book.compose(in: library, locked: true)
        XCTAssertTrue(book.busy)
        try await lock.unlock(recovery: code.compact)
        XCTAssertNil(library.writer)
        XCTAssertNil(book.desk)

        lock.lockNow()
        other.compose(in: library, locked: true)
        try await waitForPage { !other.busy }
        let desk = try XCTUnwrap(other.currentDesk)
        let day = try XCTUnwrap(other.session?.day)
        let id = try XCTUnwrap(other.passages.first?.id)
        other.edit(id) { $0.blocks[0].text = "留下文字" }
        let image = MediaFile(name: "迟到.png", width: 7, height: 5)
        let bytes = try samplePNG()
        let batch = try XCTUnwrap(other.importPhotos([library.root.appending(path: image.name)]) { _, media, _ in
            try media.save(bytes, as: image)
            lock.lockNow()
            XCTAssertNil(other.currentDesk)
            XCTAssertTrue(Task.isCancelled)
            return image
        })
        await batch.value
        try await waitForPage { library.writer == nil }
        XCTAssertTrue(desk.media.session.locked)
        try await lock.unlock(password: "654321")
        await library.open()
        let entry = try await library.store?.entry(day)
        XCTAssertEqual(entry?.passages.map(\.plainText), ["留下文字"])
        XCTAssertEqual(entry?.media, [])
    }

    func testPhotoSelectionCannotReturnIntoTheSameEditorAfterUnlockOrRetry() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: nil))
        let library = DesktopLibrary(root: try isolatedRoot().appending(path: "Notebook"), lock: lock)
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await lock.start()
        try await lock.unlock(password: "654321")
        await library.open()
        let store = try XCTUnwrap(library.store)
        _ = try await start(book, in: library, day: WritingWindow().preferred)
        let photo = library.root.deletingLastPathComponent().appending(path: "样本.png")
        try samplePNG().write(to: photo)
        book.choosePhotos()
        let first = try XCTUnwrap(book.photoSelection)
        lock.lockNow()
        try await lock.unlock(password: "654321")
        XCTAssertEqual(first.session, book.session?.id)
        XCTAssertNotEqual(first.access, store.media.session.openID)
        book.choosePhotos()
        let retry = try XCTUnwrap(book.photoSelection)
        book.finishSelection(first, with: .success([photo]))
        XCTAssertFalse(store.media.hasActiveWrites)
        XCTAssertEqual(book.photoSelection, retry)
        book.finishSelection(retry, with: nil)
        book.choosePhotos()
        let current = try XCTUnwrap(book.photoSelection)
        book.finishSelection(retry, with: .failure(JournalFailure.invalid))
        XCTAssertNil(book.notice)
        XCTAssertEqual(book.photoSelection, current)
        book.choosingPhoto = false // SwiftUI can dismiss the picker before delivering its result.
        XCTAssertFalse(book.canInsertMedia)
        book.finishSelection(current, with: .success([photo]))
        let refresh = expectation(description: "照片导入结束后刷新插入入口")
        let enabled = withObservationTracking { book.canInsertMedia } onChange: { refresh.fulfill() }
        XCTAssertFalse(enabled)
        book.choosePhotos()
        book.present(.audio)
        book.present(.drawing)
        XCTAssertNil(book.photoSelection)
        XCTAssertNil(book.sheet)
        await fulfillment(of: [refresh], timeout: 2)
        XCTAssertEqual(book.passages.flatMap(\.media).count, 1)
        XCTAssertTrue(book.canInsertMedia)
        book.choosePhotos()
        let next = try XCTUnwrap(book.photoSelection)
        store.media.beginWriteActivity()
        book.finishSelection(next, with: .success([photo]))
        store.media.endWriteActivity()
        XCTAssertTrue(book.notice?.contains("重新选择") == true)
        XCTAssertTrue(book.canInsertMedia)
        try await book.commitForClose()
    }

    func testIncompleteExpiredVisitStaysRecoverableWithoutBlockingAuthentication() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: nil))
        let library = DesktopLibrary(root: try isolatedRoot().appending(path: "Notebook"), lock: lock)
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await lock.start()
        try await lock.unlock(password: "654321")
        lock.lockNow()
        book.compose(in: library, locked: true)
        try await waitForPage { !book.busy }
        let day = try XCTUnwrap(book.session?.day)
        let id = try XCTUnwrap(book.passages.first?.id)
        let file = MediaFile(name: "图.png", width: 7, height: 5)
        let media = try XCTUnwrap(book.currentDesk?.media)
        let bytes = try samplePNG()
        try media.save(bytes, as: file)
        let original = media.url(for: file), aside = library.root.deletingLastPathComponent().appending(path: "待补")
        try FileManager.default.moveItem(at: original, to: aside)
        book.edit(id) { $0.blocks = [DiaryBlock(text: "未合入"), DiaryBlock(kind: .photo, assets: [file])] }
        lock.lockNow()
        do { try await book.commitForClose(); XCTFail() } catch {}
        await book.flush()
        do { try await book.commitForClose(); XCTFail() } catch {}
        XCTAssertTrue(library.writer === book)
        XCTAssertNil(book.currentDesk)
        try await lock.unlock(password: "654321")
        await library.open()
        XCTAssertNil(library.writer)
        XCTAssertEqual(book.notice, JournalStore.pendingNotice)
        let saved = try await library.store?.entry(day)
        XCTAssertNil(saved)
        XCTAssertEqual(try WritingInbox.pending(library.root).count, 1)
        try FileManager.default.moveItem(at: aside, to: original)
        await library.open()
        await library.open()
        let recovered = try await library.store?.entry(day)
        XCTAssertEqual(recovered?.passages.map(\.plainText), ["未合入"])
        XCTAssertEqual(recovered?.media, [file])
        XCTAssertEqual(try library.store?.media.load(file), bytes)
        XCTAssertTrue(try WritingInbox.pending(library.root).isEmpty)
    }

    func testImmediateLockCannotBeCancelledByFocusReturning() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: 0))
        let library = DesktopLibrary(root: try isolatedRoot(), lock: lock)
        library.attach(DesktopBook())
        await lock.start()
        try await lock.unlock(password: "654321")
        XCTAssertFalse(lock.covered)
        library.deactivate()
        library.activate()
        XCTAssertEqual(lock.status, .locked)
        XCTAssertNil(lock.access.openID)
        XCTAssertFalse(lock.concealed)
    }

    func testPasswordChangeCannotOutlastImmediateLock() async throws {
        let storage = try MemoryCredentials(minutes: 0)
        let lock = PrivacyLock(storage: storage)
        let (library, book, store) = try await protectedWindow(lock)
        defer { library.detach(book) }
        let original = await storage.load()
        let borrowed = try store.media.borrowing(XCTUnwrap(lock.access.openID))
        book.present(.privacy)
        await storage.onNextRead {
            XCTAssertTrue(lock.busy)
            library.deactivate()
            library.activate()
            XCTAssertEqual(lock.status, .locked)
            XCTAssertTrue(borrowed.session.locked)
        }
        do {
            _ = try await lock.prepare(.password("654321"), password: "987654", kind: .sixDigits)
            XCTFail()
        } catch LockIssue.expired {}
        let retained = await storage.load()
        XCTAssertTrue(retained == original)
        XCTAssertNil(lock.access.openID)
        try await lock.unlock(password: "654321")
        XCTAssertTrue(borrowed.session.locked)
    }

    func testSystemPromptDistinguishesReturnFromSleepAndContinuedAbsence() async throws {
        enum Outcome { case returned, cancelled, sleeping, stillAway }
        for outcome in [Outcome.returned, .cancelled, .sleeping, .stillAway] {
            let minutes = outcome == .stillAway ? 1 : 0
            weak var owner: DesktopLibrary?
            var checks = 0
            let lock = PrivacyLock(storage: try MemoryCredentials(minutes: minutes), verifyFace: {
                let library = try XCTUnwrap(owner)
                checks += 1
                let ticket = library.lock.revision
                library.deactivate(at: .now - .seconds(70))
                XCTAssertTrue(library.lock.covered)
                XCTAssertEqual(library.lock.showsUnlockPanel(submitting: ticket), library.lock.status == .locked)
                XCTAssertFalse(library.lock.showsUnlockPanel(submitting: nil))
                XCTAssertFalse(library.lock.showsUnlockPanel(submitting: ticket - 1))
                library.deactivate()
                if outcome == .stillAway { return true }
                if outcome == .sleeping { library.deactivate(protected: false) }
                library.activate()
                if outcome == .cancelled { throw CancellationError() }
                return true
            })
            let (library, book, _) = try await protectedWindow(lock)
            owner = library
            defer { library.detach(book) }
            let prior = try XCTUnwrap(lock.access.openID)
            do {
                try await lock.configure(.init(method: .both, minutes: minutes), password: "654321")
                XCTAssertEqual(outcome, .returned)
                XCTAssertEqual(lock.access.openID, prior)
                lock.lockNow()
                lock.deactivate()
                do { try await lock.unlock(password: "654321"); XCTFail() } catch LockIssue.expired {}
                XCTAssertEqual(checks, 1)
                library.activate()
                try await lock.unlock(password: "654321")
                XCTAssertEqual(checks, 2)
            } catch is CancellationError {
                XCTAssertEqual(outcome, .cancelled)
                XCTAssertEqual(lock.access.openID, prior)
            } catch LockIssue.expired {
                XCTAssertTrue(outcome == .sleeping || outcome == .stillAway)
                if outcome == .stillAway {
                    XCTAssertTrue(lock.inBackground)
                    library.activate()
                }
                XCTAssertNil(lock.access.openID)
                XCTAssertEqual(lock.status, .locked)
            }
            XCTAssertEqual(lock.options.method, outcome == .returned ? .both : .password)
        }
    }

    func testSleepDuringSaveRevokesAccessBeforeReturningAndPreservesDraft() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: nil))
        let root = try isolatedRoot().appending(path: "Notebook")
        let library = DesktopLibrary(root: root, lock: lock)
        let writer = DesktopBook()
        library.attach(writer)
        await lock.start()
        try await lock.unlock(password: "654321")
        let prior = try XCTUnwrap(lock.access.openID)
        library.deactivate()
        library.activate()
        XCTAssertEqual(lock.access.openID, prior)
        await library.open()
        let store = try XCTUnwrap(library.store)
        let borrowed = try store.media.borrowing(prior)
        let day = WritingWindow().today
        let ticket = try await store.begin(day)
        let part = Passage(beganAt: .now, blocks: [DiaryBlock(text: "等雨停。")])
        _ = try await store.save([part], in: ticket, revision: 1, mode: .finish)
        _ = try await start(writer, in: library, day: day)
        writer.edit(part.id) { $0.blocks[0].text = "雨停了，回家。" }

        // Deliberately do not yield to the pending save between notifications.
        library.deactivate()
        library.deactivate(protected: false)
        library.activate()
        library.deactivate()
        library.activate()
        XCTAssertTrue(lock.covered)
        let limit = ContinuousClock.now + .seconds(2)
        while lock.concealed && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(lock.concealed)
        XCTAssertEqual(lock.status, .locked)
        XCTAssertNil(lock.access.openID)
        XCTAssertTrue(borrowed.session.locked)
        try await lock.unlock(password: "654321")
        XCTAssertNotEqual(lock.access.openID, prior)
        XCTAssertTrue(borrowed.session.locked)
        let draft = try await store.entry(day)
        XCTAssertEqual(draft?.passages.first?.plainText, "雨停了，回家。")
        try await writer.finish()
        library.detach(writer)
        await store.closeIfLocked()
    }

    func testExportRejectsDaysRemovedBeforeGeneration() async throws {
        let root = try isolatedRoot()
        let store = try JournalStore(folder: root), writer = try JournalStore(folder: root)
        let now = try XCTUnwrap(Day("2026-12-26")).date(in: .gmt)
        let window = WritingWindow(now: now, zone: .gmt)
        for day in [window.yesterday, window.today] {
            let ticket = try await store.begin(day, at: now, zone: .gmt)
            let part = Passage(beganAt: now, blocks: [DiaryBlock(text: day.description)])
            _ = try await store.save([part], in: ticket, revision: 1, mode: .finish, at: now, zone: .gmt)
        }
        let selected = Set(try await store.days())
        XCTAssertEqual(selected.count, 2)
        let ticket = try await writer.begin(window.today, at: now, zone: .gmt)
        try await writer.remove(ticket, at: now, zone: .gmt)

        for kind in ExportKind.allCases {
            let progress = Progress(totalUnitCount: -1)
            do {
                let partial = try await store.export(kind, days: selected, progress: progress)
                partial.discard()
                XCTFail("\(kind) 漏了一天仍然导出成功")
            } catch let change as ExportSelectionChanged {
                XCTAssertEqual(change.availableDays, [window.yesterday])
                XCTAssertEqual(progress.completedUnitCount, 0)
                XCTAssertEqual(progress.totalUnitCount, -1)
            }
        }
        let retry = try await store.export(.text, days: [window.yesterday])
        defer { retry.discard() }
        XCTAssertTrue(try String(contentsOf: retry.file, encoding: .utf8).contains(window.yesterday.description))
    }

    func testReopenCleansOnlyAbandonedOwnedTransfers() throws {
        let fm = FileManager.default, base = try isolatedRoot()
        let temporary = base.appending(path: "First")
        let other = base.appending(path: "Other")
        func abandon(in root: URL) throws -> URL {
            try autoreleasepool {
                let item = try TransferFile(name: "原件", directory: true, under: root)
                try Data("模拟".utf8).write(to: item.file.appending(path: "日记.txt"))
                return item.file.deletingLastPathComponent()
            }
        }
        let orphan = try abandon(in: temporary), outside = try abandon(in: other)
        let root = orphan.deletingLastPathComponent()
        let live = try TransferFile(name: "待保存.txt", under: temporary)
        defer { live.discard() }
        try Data("模拟".utf8).write(to: live.file)
        let unknown = root.appending(path: UUID().uuidString)
        let alias = root.appending(path: UUID().uuidString)
        let forged = root.appending(path: UUID().uuidString)
        try fm.createDirectory(at: unknown, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: alias, withDestinationURL: outside)
        try fm.createDirectory(at: forged, withIntermediateDirectories: false)
        let marker = ".cijian-transfer-v1"
        XCTAssertTrue(fm.fileExists(atPath: outside.appending(path: marker).path))
        try fm.createSymbolicLink(at: forged.appending(path: marker), withDestinationURL: outside.appending(path: marker))
        let linked = base.appending(path: "Linked")
        try fm.createDirectory(at: linked, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: linked.appending(path: root.lastPathComponent),
                                  withDestinationURL: outside.deletingLastPathComponent())
        TransferFile.removeAbandoned(under: linked)
        TransferFile.removeAbandoned(under: temporary)
        XCTAssertFalse(fm.fileExists(atPath: orphan.path))
        for url in [outside, alias, unknown, forged, live.file] { XCTAssertTrue(fm.fileExists(atPath: url.path)) }
        XCTAssertEqual(try Data(contentsOf: live.file), Data("模拟".utf8))
    }

    func testReopenFolderFromBookmarkAndDeviceKey() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let choice = try await FolderVault.inspect(root, for: .create)
        let cipher = SyncCipher(folderID: choice.folderID)
        let link = try await FolderVault.connect(choice, cipher: cipher)
        // A bookmark saved by an earlier version has no location label.
        let bookmark = try JSONEncoder().encode(FolderLink(bookmark: link.bookmark, name: link.name))
        let legacy = try JSONDecoder().decode(FolderLink.self, from: bookmark)
        let reopened = try await FolderVault.open(legacy)
        XCTAssertNotNil(reopened.link.location)
        let device = SyncKeychain()
        try await device.save(cipher)
        do {
            let saved = try await SyncKeychain().load(choice.folderID)
            try await reopened.verify(XCTUnwrap(saved))
            let local = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: local) }
            let store = try JournalStore(folder: local)
            try await store.chooseSync(folderID: choice.folderID, link: legacy)
            let prior = try await store.agreement()
            let ticket = try await store.begin(WritingWindow().today)
            let sample = Passage(beganAt: .now, blocks: [DiaryBlock(text: "清晨")])
            _ = try await store.save([sample], in: ticket, revision: 1, mode: .finish)
            let sync = FolderSync(store: store, keys: device)
            sync.active = true
            await sync.update(manual: true) {}
            XCTAssertNil(sync.message)
            XCTAssertEqual(sync.lastChange?.changes, SyncChanges(written: 1))
            XCTAssertEqual(sync.destination?.number, String(choice.folderID.prefix(8)))
            let renewed = try await store.agreement()
            XCTAssertNotNil(renewed?.link?.location)
            XCTAssertEqual(renewed?.installation, prior?.installation)
            await sync.select(root, for: .renew)
            let request = try XCTUnwrap(sync.pairing)
            XCTAssertTrue(request.returning)
            XCTAssertFalse(request.changing)
            sync.cancelPairing()
            XCTAssertEqual(sync.link, renewed?.link)
        } catch {
            try? await device.remove(choice.folderID)
            throw error
        }
        try await device.remove(choice.folderID)
        let removed = try await device.load(choice.folderID)
        XCTAssertNil(removed)
    }

    private func text(in view: NSView, block: UUID? = nil) -> DesktopTextView? {
        if let ink = view as? DesktopTextView, block == nil || ink.source.id == block { return ink }
        for child in view.subviews {
            if let ink = text(in: child, block: block) { return ink }
        }
        return nil
    }

    func testCaretFollowsTheTypeSizeWithoutMovingTheInputAnchor() throws {
        final class EditingWindow: NSWindow { override var isKeyWindow: Bool { true } }
        let window = EditingWindow(contentRect: .init(x: 0, y: 0, width: 360, height: 120),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        let view = DesktopTextView(frame: .init(x: 0, y: 0, width: 360, height: 120))
        window.contentView = view
        defer { window.contentView = nil }
        let layout = try XCTUnwrap(view.layoutManager), container = try XCTUnwrap(view.textContainer)
        var heading = JournalTypography()
        heading.apply(.paragraph(.title), reference: JournalTypography())
        let caption = JournalTypography.captionAttributes(bodySize: InkParagraph.body.size)
        for style in [JournalTypography().writingAttributes(), caption, heading.writingAttributes()] {
            let font = try XCTUnwrap(style[.font] as? NSFont)
            view.textStorage?.setAttributedString(NSAttributedString(string: "暮色", attributes: style))
            view.setSelectedRange(.init(location: 2, length: 0))
            view.typingAttributes = style
            layout.ensureLayout(for: container)
            XCTAssertTrue(window.makeFirstResponder(view))
            func anchor() -> NSRect {
                let screen = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
                return view.convert(window.convertFromScreen(screen), from: nil)
            }
            let end = anchor()
            view.updateInsertionPointStateAndRestartTimer(true)
            let indicator = try XCTUnwrap(view.caret)
            let frame = indicator.frame
            XCTAssertEqual(frame.height, font.pointSize + 2, accuracy: 0.1)
            XCTAssertEqual(frame.midX - end.midX, 1.5, accuracy: 0.1)
            XCTAssertLessThanOrEqual(frame.maxY, end.maxY + 0.1)
            view.updateInsertionPointStateAndRestartTimer(false)
            XCTAssertEqual(indicator.frame, frame)
            XCTAssertEqual(anchor(), end)
            view.setSelectedRange(.init(location: 1, length: 0))
            XCTAssertEqual(indicator.frame.midX, anchor().midX, accuracy: 0.1)
            view.setSelectedRange(.init(location: 0, length: 1))
            XCTAssertEqual(indicator.displayMode, .hidden)
        }
    }

    func testReflowAndSelectionAcrossSpread() async throws {
        let book = DesktopBook()
        let part = UUID()
        let original = "从外套口袋里摸出一块扁扁的石头。才想起昨晚拍的照片还没看。🌊走到岸边，站了一会儿。"
        let field = DiaryBlock(text: original)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 680, height: 510),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = NSHostingView(rootView: AnyView(Color.clear))
        window.contentView = view
        defer { window.contentView = nil }
        let selection = (original as NSString).range(of: "🌊走到岸边")
        weak var first: DesktopTextView?
        var initial: CGFloat?
        for width: CGFloat in [640, 290, 426, 640] {
            view.rootView = AnyView(ScrollView {
                VStack(spacing: 0) {
                    DesktopInk(book: book, passage: part, block: field, editing: true)
                        .frame(width: width)
                    Color.clear.frame(width: width, height: 40)
                }
            }.frame(width: width, height: 500))
            view.layoutSubtreeIfNeeded()
            await Task.yield()
            let ink = try XCTUnwrap(text(in: view))
            if initial == nil {
                first = ink
                initial = ink.frame.height
                ink.setSelectedRange(selection)
            }
            XCTAssertTrue(first === ink)
            XCTAssertEqual(ink.focusRingType, .none)
            XCTAssertEqual(ink.selectedRange(), selection)
            let storage = try XCTUnwrap(ink.textStorage)
            XCTAssertEqual((storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize, 20)
            XCTAssertNil(JournalTypography.styles(storage))
            let layout = try XCTUnwrap(ink.layoutManager), container = try XCTUnwrap(ink.textContainer)
            layout.ensureLayout(for: container)
            XCTAssertEqual(container.size.width, width, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(ink.frame.height, layout.usedRect(for: container).maxY)
            if width == 290 { XCTAssertGreaterThan(ink.frame.height, try XCTUnwrap(initial)) }
        }
        let ink = try XCTUnwrap(first)
        XCTAssertTrue(window.makeFirstResponder(ink))
        ink.setSelectedRange(selection)
        ink.pageActive = false
        ink.changePageFocus()
        XCTAssertFalse(window.firstResponder === ink)
        XCTAssertFalse(ink.shouldChangeText(in: selection, replacementString: "隐藏页"))
        ink.pageActive = true
        ink.changePageFocus()
        XCTAssertTrue(window.firstResponder === ink)
        XCTAssertEqual(ink.selectedRange(), selection)
        let text = try XCTUnwrap(ink.textStorage)
        _ = JournalTypography.format(.bold, in: text, selection: selection, style: JournalTypography())
        let styles = try XCTUnwrap(JournalTypography.styles(text))
        XCTAssertEqual(styles, [TextRun(start: selection.location, length: selection.length, bold: true)])
        let phone = JournalTypography.render(DiaryBlock(text: original, styles: styles))
        XCTAssertEqual((phone.attribute(.font, at: selection.location, effectiveRange: nil) as? NSFont)?.pointSize, 16.5)
    }

    private func waitForPage(_ ready: () -> Bool, line: UInt = #line) async throws {
        let limit = ContinuousClock.now + .seconds(2)
        while !ready() && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(ready(), line: line)
    }

    private func start(_ book: DesktopBook, in library: DesktopLibrary, day: Day) async throws -> UUID {
        book.compose(in: library, day: day)
        try await waitForPage { !book.busy }
        return try XCTUnwrap(book.passages.last?.id, book.notice ?? "落笔失败")
    }

    private func protectedWindow(_ lock: PrivacyLock) async throws -> (DesktopLibrary, DesktopBook, JournalStore) {
        let library = DesktopLibrary(root: try isolatedRoot().appending(path: "Notebook"), lock: lock)
        let book = DesktopBook()
        library.attach(book)
        await lock.start()
        try await lock.unlock(password: "654321")
        await library.open()
        return (library, book, try XCTUnwrap(library.store))
    }

    func testWritingDateMatchesBothLinesOfTheReadingPage() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        let store = try XCTUnwrap(library.store)
        let id = try await start(book, in: library, day: WritingWindow().today)
        book.edit(id) { $0.blocks[0].text = "窗前下起了雨。" }

        for size in [CGSize(width: 410, height: 460), CGSize(width: 1120, height: 758)] {
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            defer { window.contentView = nil }
            // Compare the same header in AppKit, without storing reference images or opening the window.
            func date(_ day: Day, role: DesktopPage.Role) async throws -> Data {
                let page = DesktopPage(book: book, store: store, entry: JournalEntry(day: day),
                                       size: size, role: role, active: true)
                let view = NSHostingView(rootView: page.frame(width: size.width, height: size.height)
                    .background(Color.white).foregroundStyle(Color.black)
                    .environment(\.accessibilityEnabled, true))
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                await Task.yield()
                view.layoutSubtreeIfNeeded()
                let paper = DesktopPaper(day: day, page: .writing, size: size, scale: window.backingScaleFactor, face: .current)
                let rect = CGRect(x: 0, y: 0, width: size.width / 2, height: floor(paper.header))
                if role == .primary {
                    let area = window.convertToScreen(view.convert(rect, to: nil))
                    let elements = try XCTUnwrap(view.accessibilityChildrenInNavigationOrder())
                    XCTAssertEqual(elements.filter { area.contains($0.accessibilityFrame()) }.count, 1)
                    let tools = area.offsetBy(dx: area.width, dy: 0)
                    let frames = elements.map { $0.accessibilityFrame() }.filter { tools.contains($0) }
                    let insert = try XCTUnwrap(frames.min { $0.minX < $1.minX })
                    XCTAssertGreaterThanOrEqual(insert.width, 32)
                    XCTAssertGreaterThanOrEqual(insert.height, 36)
                }
                let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
                view.cacheDisplay(in: rect, to: image)
                return try XCTUnwrap(image.representation(using: .png, properties: [:]))
            }
            var previous: Data?
            for day in [Day("2026-12-07")!, Day("2026-12-27")!] {
                let reading = try await date(day, role: .preview)
                let writing = try await date(day, role: .primary)
                XCTAssertEqual(writing, reading)
                if let previous { XCTAssertNotEqual(writing, previous) }
                previous = writing
            }
        }
        try await book.finish()
    }

    private func samplePNG() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 7, pixelsHigh: 5,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.setColor(.orange, atX: 2, y: 3)
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testLongEntryPreparesTheLastPhotoForWritingAndTheFirstForReading() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        let store = try XCTUnwrap(library.store), day = WritingWindow().today
        let first = MediaFile(name: "清晨.png", width: 7, height: 5)
        let last = MediaFile(name: "黄昏.png", width: 7, height: 5)
        let blocks = [DiaryBlock(kind: .photo, assets: [first]),
                      DiaryBlock(text: String(repeating: "沿着河岸往前走。\n", count: 100)),
                      DiaryBlock(kind: .photo, text: "最后一张", assets: [last])]
        let ticket = try await store.begin(day)
        _ = try await store.save([Passage(beganAt: .now, blocks: blocks)], in: ticket, revision: 1, mode: .finish)
        _ = try await start(book, in: library, day: day)
        XCTAssertEqual(book.focusBlock, book.passages.last?.blocks.last?.id)
        XCTAssertEqual(book.firstScreen?.unavailable, [last.id])
        try await book.finish()
        XCTAssertEqual(book.firstScreen?.unavailable, [first.id])
    }

    func testFirstScreenRechecksSizeScaleFontAndAdditionalTitleDuringDecode() async throws {
        let store = try JournalStore(folder: isolatedRoot())
        let file = MediaFile(name: "渡口.png", width: 7, height: 5)
        try store.media.save(samplePNG(), as: file)
        let clips = (0..<10).map { MediaFile(name: "声音\($0).m4a") }
        let parts = [Passage(blocks: [DiaryBlock(kind: .audio, assets: clips), DiaryBlock(kind: .photo, assets: [file])])]
        let day = WritingWindow().today, size = CGSize(width: 600, height: 500)
        let original = DesktopPaper(day: day, page: .original, size: size, scale: 1, face: .kai)
        let scaled = DesktopPaper(day: day, page: .original, size: size, scale: 2, face: .kai)
        let changed = DesktopPaper(day: day, page: .original, size: size, scale: 2, face: .song)
        let additional = DesktopPaper(day: day, page: .additional, size: size, scale: 2, face: .song)
        XCTAssertGreaterThan(try XCTUnwrap(scaled.targets(parts).first?.1), try XCTUnwrap(original.targets(parts).first?.1))
        // The photo just enters the original page. The subtitle pushes it below the fold.
        XCTAssertTrue(additional.targets(parts).isEmpty)
        @MainActor final class Decodes { var count = 0 }
        let decodes = Decodes()
        let layouts = [original, scaled, changed]
        let screen = try await DesktopFirstScreen.$beforeDecode.withValue({ _ in decodes.count += 1 }) {
            try await DesktopFirstScreen.prepare(parts, in: store.media) {
                layouts[min(decodes.count, layouts.count - 1)]
            }
        }
        XCTAssertEqual(decodes.count, 3)
        XCTAssertEqual(screen?.paper, changed)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let book = DesktopBook()
        book.window = window
        let smaller = try await DesktopFirstScreen.$beforeDecode.withValue({ _ in
            decodes.count += 1
            window.setContentSize(CGSize(width: 440, height: 460))
        }) {
            try await book.prepareImages(parts, for: day, in: store.media)
        }
        XCTAssertEqual(decodes.count, 4)
        XCTAssertNil(smaller)
    }

    func testResizeAfterDayChangeAndSealRefreshesImagesWithoutSavingTwice() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 800, height: 680),
                              styleMask: .borderless, backing: .buffered, defer: false)
        book.window = window
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        let store = try XCTUnwrap(library.store), today = WritingWindow().today, yesterday = WritingWindow().yesterday
        let file = MediaFile(name: "雨后.png", width: 7, height: 5)
        try store.media.save(samplePNG(), as: file)
        let ticket = try await store.begin(yesterday)
        let part = Passage(beganAt: .now, blocks: [DiaryBlock(kind: .photo, assets: [file])])
        _ = try await store.save([part], in: ticket, revision: 1, mode: .finish)
        let id = try await start(book, in: library, day: today)
        book.edit(id) { $0.blocks[0].text = "傍晚下了雨。" }
        book.typing = true
        var commits = 0
        try await DraftProgress.$didCommit.withValue({
            commits += 1
            window.setContentSize(.init(width: commits == 1 ? 640 : 920, height: 680))
        }) {
            try await book.changeDay()
            XCTAssertFalse(book.typing)
            XCTAssertEqual(book.firstScreen?.paper, book.paper(for: yesterday, page: .writing))
            XCTAssertEqual(book.firstScreen?.paper.size.width, 640)
            try await book.finish(sealing: true)
        }
        XCTAssertEqual(commits, 2)
        XCTAssertEqual(book.firstScreen?.paper.size.width, 920)
        XCTAssertEqual(book.firstScreen?.paper, book.paper(for: yesterday, page: .original))
        XCTAssertNotNil(book.page?.manualSeal)
        XCTAssertFalse(book.editing)
        let other = try await store.entry(today)
        XCTAssertEqual(other?.passages.first?.plainText, "傍晚下了雨。")
    }

    func testDeactivationSavesDuringPagePreparation() async throws {
        let root = try isolatedRoot()
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        let store = try XCTUnwrap(library.store)
        let day = WritingWindow().today
        let file = MediaFile(name: "山间.png", width: 7, height: 5)
        try store.media.save(samplePNG(), as: file)
        let id = try await start(book, in: library, day: day)
        book.edit(id) { $0.blocks = [DiaryBlock(kind: .photo, text: "刚写的图注", assets: [file])] }
        var close: Task<Bool, Never>?
        @MainActor func requestClose() {
            XCTAssertTrue(book.busy && book.canClose)
            close = Task.immediate {
                let accepted = await book.saveForClose()
                XCTAssertFalse(book.busy)
                return accepted
            }
        }
        try await DesktopFirstScreen.$beforeDecode.withValue({ _ in
            requestClose()
            library.deactivate()
            let end = ContinuousClock.now + .seconds(2)
            while try await store.entry(day) == nil, ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(5))
            }
            let saved = try await store.entry(day)
            XCTAssertEqual(saved?.passages.first?.plainText, "刚写的图注")
            XCTAssertNil(saved?.sealedAt)
            library.activate()
            throw JournalFailure.unavailableMedia
        }) {
            do { try await book.finish(sealing: true); XCTFail() } catch JournalFailure.unavailableMedia {}
        }
        let failed = await close?.value
        XCTAssertEqual(failed, false)
        XCTAssertTrue(book.editing && !book.busy)
        book.edit(id) { $0.blocks[0].text = "改过的图注" }
        for sealing in [false, true] {
            if sealing { _ = try await start(book, in: library, day: day) }
            var commits = 0
            try await DraftProgress.$didCommit.withValue({ commits += 1 }) {
                try await DesktopFirstScreen.$beforeDecode.withValue({ _ in requestClose() }) {
                    try await book.finish(sealing: sealing)
                }
            }
            let accepted = await close?.value
            XCTAssertEqual(accepted, true)
            XCTAssertEqual(commits, 1)
            XCTAssertEqual(book.page?.passages.first?.plainText, "改过的图注")
            XCTAssertEqual(book.page?.manualSeal != nil, sealing)
        }
    }

    func testScrolledImageBlocksOnlyASealThatStillReferencesIt() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        let store = try XCTUnwrap(library.store)
        let id = try await start(book, in: library, day: WritingWindow().today)
        let ticket = try XCTUnwrap(book.session)
        let file = MediaFile(name: "长街.png", width: 7, height: 5)
        try store.media.save(Data([1, 2, 3]), as: file)
        let text = DiaryBlock(text: String(repeating: "路很长。\n", count: 100))
        let photo = DiaryBlock(kind: .photo, assets: [file])
        book.edit(id) { $0.blocks = [text, photo, DiaryBlock(text: text.text)] }
        let view = DesktopAttachment(block: photo, measure: PaperMeasure(width: 420, room: 0.6, height: 640),
                                     media: store.media, editing: true)
            .environment(\.writingImageFailures, ticket.imageFailures)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 420, height: 640),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitForPage { ticket.imageFailures.snapshot.contains(file.id) }
        window.contentView = nil

        await book.flush()
        let saved = try await store.entry(ticket.day)
        XCTAssertEqual(saved?.media, [file])
        do { try await book.finish(sealing: true); XCTFail() } catch is MediaVault.IncompleteSeal {}
        XCTAssertTrue(book.editing)
        book.edit(id) { $0.blocks.remove(at: 1) }
        try await book.finish(sealing: true)
        XCTAssertNotNil(book.page?.manualSeal)
        XCTAssertEqual(book.page?.media, [])
    }

    func testMissingFirstImageKeepsTheOriginalAndTheLiveDraft() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        await library.open()
        let store = try XCTUnwrap(library.store), day = WritingWindow().today
        let file = MediaFile(name: "长椅.png", width: 7, height: 5)
        let caption = DiaryBlock(kind: .photo, text: "雨后的长椅", assets: [file])
        let part = Passage(beganAt: .now, city: "青岛", blocks: [DiaryBlock(text: "夜里有风。"), caption])
        let ticket = try await store.begin(day)
        let original = try await store.save([part], in: ticket, revision: 1, mode: .finish)
        book.searchHistory()
        book.read(day, in: store)
        try await waitForPage { book.textOption != nil }
        XCTAssertFalse(book.searching)
        XCTAssertEqual(book.page, original)
        XCTAssertFalse(book.textOnly)
        XCTAssertEqual(book.firstScreen?.unavailable, [file.id])
        try XCTUnwrap(book.textOption)()
        book.notice = nil
        try await waitForPage { book.textOnly }
        XCTAssertEqual(book.page, original)
        let displayed = try XCTUnwrap(book.page?.passages.first?.textForReading)
        XCTAssertEqual(displayed.blocks.last?.text, "〔照片〕\n雨后的长椅")
        XCTAssertEqual(displayed.signature, part.signature)
        XCTAssertTrue(displayed.media.isEmpty)
        book.pin(day, in: store)
        XCTAssertTrue(book.textReference)
        // Even a command from the text-only view must re-open the real ticket.
        _ = try await start(book, in: library, day: day)
        XCTAssertFalse(book.textOnly)
        try await book.changeDay()
        try await book.changeDay()
        XCTAssertEqual(book.firstScreen?.unavailable, [file.id])
        XCTAssertEqual(book.passages.first?.blocks.last, caption)
        try await book.finish()
        XCTAssertNil(library.writer)
        XCTAssertEqual(book.page, original)
        book.unpin()
        book.notice = nil

        let bytes = try samplePNG()
        try store.media.save(bytes, as: file)
        _ = try await start(book, in: library, day: day)
        XCTAssertEqual(book.passages.first?.media, [file])
        let handoff = try XCTUnwrap(book.firstScreen)
        let access = try XCTUnwrap(store.media.session.openID)
        XCTAssertNil(handoff.take(file, access: UUID()))
        XCTAssertNotNil(handoff.take(file, access: access))
        XCTAssertNil(handoff.take(file, access: access))
        book.edit(part.id) { $0.blocks[0].text = "风停了。" }
        try store.media.removeOriginal(at: store.media.url(for: file))
        do { try await book.finish(sealing: true); XCTFail() } catch is MediaVault.IncompleteSeal {}
        XCTAssertTrue(book.editing && !book.busy)
        XCTAssertEqual(book.passages.first?.plainText, "风停了。\n雨后的长椅")
        // No further keystroke should be needed to restart draft saving.
        let end = ContinuousClock.now + .seconds(2)
        var unsealed = try await store.entry(day)
        while unsealed == original && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
            unsealed = try await store.entry(day)
        }
        XCTAssertEqual(unsealed?.passages.first?.blocks.first?.text, "风停了。")
        XCTAssertNil(unsealed?.sealedAt)
        try await book.finish()
        XCTAssertFalse(book.editing)
        XCTAssertEqual(book.page, unsealed)
        try store.media.save(bytes, as: file)
        book.read(day, in: store)
        try await waitForPage { book.firstScreen?.unavailable.isEmpty == true }
        XCTAssertFalse(book.textOnly)
        XCTAssertEqual(book.page?.media, [file])
        XCTAssertEqual(book.page?.passages.first?.blocks.last, caption)
        XCTAssertEqual(try store.media.load(file), bytes)
    }

    func testTypingContinuesBeforeTextAfterMedia() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: nil))
        let library = DesktopLibrary(root: try isolatedRoot().appending(path: "Notebook"), lock: lock)
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await lock.start()
        try await lock.unlock(password: "654321")
        await library.open()
        let id = try await start(book, in: library, day: WritingWindow().today)
        let media = try XCTUnwrap(book.store?.media)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 440, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil }
        func field(_ block: DiaryBlock) -> DesktopTextView {
            let ink = DesktopTextView(frame: .init(x: 0, y: 0, width: 410, height: 80))
            ink.book = book
            ink.passage = id
            ink.source = block
            ink.isEditable = true
            ink.textStorage?.setAttributedString(JournalTypography.render(block))
            window.contentView = ink
            ink.requestFocus()
            return ink
        }

        book.edit(id) { $0.blocks[0].text = "甲🌊乙" }
        let first = field(try XCTUnwrap(book.passages.first?.blocks.first))
        let selection = NSRange(location: 1, length: 2)
        first.setSelectedRange(selection)
        await library.lockNow()
        window.contentView = nil
        try await lock.unlock(password: "654321")
        let restored = field(try XCTUnwrap(book.passages.first?.blocks.first))
        XCTAssertEqual(restored.selectedRange(), selection)
        XCTAssertFalse(window.firstResponder === restored)
        book.rememberSelection()
        XCTAssertEqual(book.anchor?.offset, 3)
        let file = try await DiaryImages.store(samplePNG(), in: media, drawing: true)
        try await book.insert(DiaryBlock(kind: .drawing, assets: [file]), began: .now)
        let tail = field(try XCTUnwrap(book.passages.first?.blocks.last))
        XCTAssertEqual(tail.selectedRange(), NSRange(location: 0, length: 0))
        tail.insertText("丙", replacementRange: tail.selectedRange())
        XCTAssertEqual(book.passages.first?.blocks.map(\.text), ["甲🌊", "", "丙乙"])
        let drawing = try XCTUnwrap(book.passages.first?.blocks.first { $0.kind == .drawing })
        book.arrange(id, drawing, .insertText(after: true))
        tail.requestFocus()
        XCTAssertEqual(tail.selectedRange().location, 0)
        try await book.finish()
    }

    func testFirstDrawingKeepsItsLocalTimeAndEditedPlaceAfterMoving() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook(), window = WritingWindow()
        library.attach(book)
        await library.open()
        let id = try await start(book, in: library, day: window.today)
        let store = try XCTUnwrap(book.store)
        let time = Date(timeIntervalSince1970: 1_781_611_200)
        book.rememberSelection()
        book.markStart(at: time - 60, zone: .gmt)
        book.discardMark(at: time - 60)
        XCTAssertNil(book.passages.first?.beganAt)
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 20_700))
        book.markStart(at: time, zone: zone)
        let drawing = try await DiaryImages.store(samplePNG(), in: store.media, drawing: true)
        try await book.insert(DiaryBlock(kind: .drawing, assets: [drawing]), began: time)
        book.discardMark(at: time)
        book.specify(id, city: " 杭州 ", place: "湖边\n长椅")
        try await book.move(id)
        let destination = try await store.entry(window.yesterday)
        let part = try XCTUnwrap(destination?.passages.first)
        XCTAssertEqual(part.id, id)
        XCTAssertEqual(part.beganAt, time)
        XCTAssertEqual(part.offsetSeconds, 20_700)
        XCTAssertEqual(part.city, "杭州")
        XCTAssertEqual(part.place, "湖边 长椅")
        try await book.finish()
    }

    func testParagraphIndentationPreservesStylesAndNativeUndo() async throws {
        @MainActor final class UndoSource: NSObject, NSTextViewDelegate {
            let manager = UndoManager()
            func undoManager(for view: NSTextView) -> UndoManager? { manager }
        }
        let input = DesktopTextView(frame: .init(x: 0, y: 0, width: 440, height: 160))
        let undo = UndoSource()
        input.delegate = undo
        input.textStorage?.delegate = input
        input.isRichText = true
        input.allowsUndo = true
        undo.manager.groupsByEvent = false
        func action(_ edit: () -> Void) {
            undo.manager.beginUndoGrouping()
            edit()
            undo.manager.endUndoGrouping()
        }
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook(), day = WritingWindow().today
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        input.passage = try await start(book, in: library, day: day)
        input.book = book
        input.source = try XCTUnwrap(book.passages.first?.blocks.first)
        let store = try XCTUnwrap(book.store)
        let layout = try XCTUnwrap(input.layoutManager), container = try XCTUnwrap(input.textContainer)
        input.textContainerInset = .zero
        container.lineFragmentPadding = 0
        input.typingAttributes = JournalTypography().writingAttributes()
        func origin() -> CGFloat {
            layout.ensureLayout(for: container)
            return layout.extraLineFragmentUsedRect.minX
        }
        let indent = origin()
        XCTAssertGreaterThan(indent, 0)
        action { input.deleteBackward(nil) }
        XCTAssertTrue(input.string.isEmpty)
        XCTAssertNil(book.passages.first?.beganAt)
        XCTAssertFalse(book.typing)
        XCTAssertEqual(origin(), 0, accuracy: 0.1)
        undo.manager.undo()
        XCTAssertEqual(origin(), indent, accuracy: 0.1)
        undo.manager.redo()
        XCTAssertEqual(origin(), 0, accuracy: 0.1)
        let current = NSRange(location: NSNotFound, length: 0)
        action { input.insertText(" 　乙", replacementRange: current) }
        XCTAssertFalse(JournalTypography(input.typingAttributes).indented)
        action { input.insertNewline(nil) }
        XCTAssertEqual(input.string, " 　乙\n 　")
        undo.manager.undo()
        XCTAssertEqual(input.string, " 　乙")
        undo.manager.redo()
        XCTAssertEqual(input.string, " 　乙\n 　")
        XCTAssertFalse(JournalTypography(input.typingAttributes).indented)

        action { input.insertText("丙", replacementRange: current) }
        XCTAssertEqual(book.passages.first?.plainText, " 　乙\n 　丙")
        try await book.finish()
        let entry = try await store.entry(day)
        let saved = try XCTUnwrap(entry?.passages.first?.blocks.first)
        XCTAssertEqual(saved.text, " 　乙\n 　丙")
        XCTAssertEqual(saved.styles, [TextRun(start: 0, length: 7, flush: true)])

        input.book = nil
        undo.manager.removeAllActions()
        let storage = try XCTUnwrap(input.textStorage)
        let block = DiaryBlock(text: "甲\n乙🌊", styles: [TextRun(start: 3, length: 2, bold: true)])
        storage.setAttributedString(JournalTypography.page(block, editing: true))
        let start = NSRange(location: 2, length: 0)
        input.setSelectedRange(start)
        action { input.deleteBackward(nil) }
        XCTAssertEqual(input.string, block.text)
        XCTAssertEqual(input.selectedRange(), start)
        let flush = [TextRun(start: 2, length: 1, flush: true), TextRun(start: 3, length: 2, bold: true, flush: true)]
        XCTAssertEqual(JournalTypography.styles(storage), flush)
        undo.manager.undo()
        XCTAssertEqual(JournalTypography.styles(storage), block.styles)
        undo.manager.redo()
        XCTAssertEqual(JournalTypography.styles(storage), flush)
        input.setSelectedRange(start)
        action { input.deleteBackward(nil) }
        XCTAssertEqual(input.string, "甲乙🌊")
        undo.manager.undo()
        XCTAssertEqual(input.string, block.text)
        XCTAssertEqual(JournalTypography.styles(storage), flush)
        let restored = try XCTUnwrap(storage.attribute(.paragraphStyle, at: 2, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(restored.firstLineHeadIndent, 0)
        undo.manager.redo()
        XCTAssertEqual(input.string, "甲乙🌊")

        input.setSelectedRange(NSRange(location: 0, length: 1))
        action { input.deleteBackward(nil) }
        XCTAssertEqual(input.string, "乙🌊")
        let heading = DiaryBlock(text: "甲\n题", styles: [TextRun(start: 2, length: 1, paragraph: .title)])
        storage.setAttributedString(JournalTypography.page(heading, editing: true))
        input.setSelectedRange(start)
        action { input.deleteBackward(nil) }
        XCTAssertEqual(input.string, "甲题")
    }

    func testEmptyPagePromptFollowsTheEditingBlockAndMarkedText() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        _ = try await start(book, in: library, day: WritingWindow().today)
        let store = try XCTUnwrap(book.store)
        let view = NSHostingView(rootView: DesktopSpread(book: book, store: store,
                                                        entry: try XCTUnwrap(book.page), active: true))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 620, height: 580),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        try await waitForPage { book.editor != nil && book.focusBlock == nil }
        let input = try XCTUnwrap(book.editor)
        let current = NSRange(location: NSNotFound, length: 0)
        let end = NSRange(location: 3, length: 0)
        XCTAssertEqual(input.visiblePlaceholder, "此刻……")
        input.setMarkedText("hen", selectedRange: end, replacementRange: current)
        XCTAssertTrue(input.hasMarkedText())
        XCTAssertNil(input.visiblePlaceholder)
        XCTAssertEqual(book.passages.first?.plainText, "")
        XCTAssertNil(book.passages.first?.beganAt)
        input.setMarkedText("", selectedRange: .init(), replacementRange: current)
        XCTAssertNotNil(input.visiblePlaceholder)
        XCTAssertNil(book.passages.first?.beganAt)
        input.setMarkedText("hen", selectedRange: end, replacementRange: current)
        input.insertText("很", replacementRange: current)
        XCTAssertNil(input.visiblePlaceholder)
        XCTAssertEqual(book.passages.first?.plainText, "很")
        XCTAssertNotNil(book.passages.first?.beganAt)
        let original = input.source.id
        try await book.finish()

        // Resuming keeps the first passage and appends a second, empty one.
        _ = try await start(book, in: library, day: WritingWindow().today)
        view.rootView = DesktopSpread(book: book, store: store, entry: try XCTUnwrap(book.page), active: true)
        view.layoutSubtreeIfNeeded()
        try await waitForPage { book.editor != nil && book.focusBlock == nil }
        let previous = try XCTUnwrap(text(in: view, block: original))
        let fresh = try XCTUnwrap(book.editor)
        XCTAssertNil(fresh.visiblePlaceholder)
        XCTAssertTrue(window.makeFirstResponder(previous))
        previous.selectAll(nil)
        previous.deleteBackward(nil)
        try await waitForPage { previous.visiblePlaceholder != nil }
        XCTAssertNil(fresh.visiblePlaceholder)
        XCTAssertTrue(window.makeFirstResponder(fresh))
        try await waitForPage { fresh.visiblePlaceholder != nil }
        XCTAssertNil(previous.visiblePlaceholder)
        fresh.setMarkedText("hen", selectedRange: end, replacementRange: current)
        XCTAssertNil(previous.visiblePlaceholder)
        XCTAssertNil(fresh.visiblePlaceholder)
        fresh.setMarkedText("", selectedRange: .init(), replacementRange: current)
        XCTAssertNotNil(fresh.visiblePlaceholder)
        XCTAssertEqual(book.passages.count, 2)

        let file = try await DiaryImages.store(samplePNG(), in: store.media, drawing: true)
        let drawing = DiaryBlock(kind: .drawing, assets: [file])
        try await book.insert(drawing, began: .now)
        view.layoutSubtreeIfNeeded()
        try await waitForPage { book.focusBlock == nil }
        let caption = try XCTUnwrap(text(in: view, block: drawing.id))
        XCTAssertNil(caption.visiblePlaceholder)
        let tail = try XCTUnwrap(book.editor)
        XCTAssertTrue(tail.string.isEmpty)
        XCTAssertNil(tail.visiblePlaceholder)
        try await book.finish()
    }

    func testCancellingCompositionBetweenCharactersKeepsOriginalFormatting() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook(), day = WritingWindow().today
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        let store = try XCTUnwrap(library.store)
        let old = NSAttributedString(string: "晨光", attributes: [.font: NSFont.boldSystemFont(ofSize: 16)])
        let bytes = try old.data(from: NSRange(location: 0, length: old.length),
                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let legacy = DiaryBlock(text: old.string, legacyRTF: bytes)
        XCTAssertEqual(JournalTypography.legacyText(legacy)?.string, old.string)
        let runs = [TextRun(start: 0, length: 1, bold: true), TextRun(start: 1, length: 1, bold: true)]
        let blocks = [legacy, DiaryBlock(text: "暮色", styles: runs)]
        let ticket = try await store.begin(day)
        _ = try await store.save([Passage(beganAt: .now, blocks: blocks)], in: ticket, revision: 1, mode: .finish)
        _ = try await start(book, in: library, day: day)
        let view = NSHostingView(rootView: DesktopSpread(book: book, store: store, entry: try XCTUnwrap(book.page), active: true))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 620, height: 580),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        try await waitForPage { book.editor != nil && book.focusBlock == nil }
        let current = NSRange(location: NSNotFound, length: 0)
        for block in blocks {
            let input = try XCTUnwrap(text(in: view, block: block.id))
            XCTAssertTrue(window.makeFirstResponder(input))
            input.setSelectedRange(NSRange(location: 1, length: 0))
            input.setMarkedText("hen", selectedRange: NSRange(location: 3, length: 0), replacementRange: current)
            XCTAssertTrue(input.hasMarkedText())
            input.setMarkedText("", selectedRange: .init(), replacementRange: current)
            XCTAssertEqual(input.source, block)
        }
        XCTAssertFalse(book.typing)
        try await book.finish()
        let saved = try await store.entry(day)
        XCTAssertEqual(saved?.passages.first?.blocks, blocks)
    }

    func testCancellingMarkedReplacementSavesTheTextLeftInTheEditor() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook(), day = WritingWindow().today
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        let id = try await start(book, in: library, day: day)
        let store = try XCTUnwrap(book.store)
        let input = DesktopTextView(frame: .init(x: 0, y: 0, width: 440, height: 80))
        input.book = book
        input.passage = id
        input.source = try XCTUnwrap(book.passages.first?.blocks.first)
        let window = NSWindow(contentRect: input.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = input
        defer { window.contentView = nil }
        XCTAssertTrue(window.makeFirstResponder(input))
        let current = NSRange(location: NSNotFound, length: 0)
        func mark(_ value: String, replacing range: NSRange) {
            input.setMarkedText(value, selectedRange: NSRange(location: value.utf16.count, length: 0),
                                replacementRange: range)
        }

        mark("he", replacing: current)
        library.deactivate()
        library.activate()
        try await waitForPage { !library.lock.concealed }
        XCTAssertEqual(book.passages.first?.plainText, "he")
        let began = try XCTUnwrap(book.passages.first?.beganAt)
        input.selectAll(nil)
        mark("h", replacing: input.selectedRange())
        XCTAssertEqual(book.passages.first?.plainText, "he")
        mark("", replacing: current)
        XCTAssertFalse(input.hasMarkedText())
        XCTAssertEqual(input.string, "")
        XCTAssertEqual(book.passages.first?.plainText, "")
        await book.flush()
        let cleared = try await store.entry(day)
        XCTAssertTrue(cleared?.isEmpty ?? true)

        input.insertText("甲🌊乙", replacementRange: current)
        mark("hen", replacing: NSRange(location: 1, length: 2))
        XCTAssertEqual(book.passages.first?.plainText, "甲🌊乙")
        mark("", replacing: current)
        XCTAssertEqual(input.string, "甲乙")
        XCTAssertEqual(book.passages.first?.beganAt, began)
        try await book.finish()
        let saved = try await store.entry(day)
        XCTAssertEqual(saved?.passages.first?.plainText, "甲乙")
    }

    func testDelayedPhotoMapsLiveInputAndSelectionAcrossTheActualSplit() async throws {
        let root = try isolatedRoot()
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        let id = try await start(book, in: library, day: WritingWindow().today)
        book.edit(id) { $0.blocks[0].text = "甲乙丙丁" }
        let view = NSHostingView(rootView: DesktopSpread(book: book, store: try XCTUnwrap(book.store),
                                                        entry: try XCTUnwrap(book.page), active: true))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 620, height: 680),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        try await waitForPage { book.editor != nil && book.focusBlock == nil }
        let url = root.appending(path: "待插入.png")
        try samplePNG().write(to: url)
        func insert(at offset: Int, whileWaiting type: @escaping @MainActor (DesktopTextView) -> Void) async throws -> DesktopTextView {
            let input = try XCTUnwrap(book.editor)
            input.setSelectedRange(NSRange(location: offset, length: 0))
            let job = try XCTUnwrap(book.importPhotos([url]) { url, media, access in
                type(input)
                return try await DesktopMedia.importPhoto(url, into: media, access: access)
            })
            await job.value
            view.layoutSubtreeIfNeeded()
            try await waitForPage { book.focusBlock == nil }
            let current = try XCTUnwrap(book.editor)
            XCTAssertTrue(window.firstResponder === current)
            XCTAssertFalse(input.hasMarkedText())
            return current
        }

        let composed = try await insert(at: 1) { input in
            input.setMarkedText("看🌊", selectedRange: NSRange(location: 3, length: 0), replacementRange: input.selectedRange())
            XCTAssertTrue(input.hasMarkedText())
        }
        XCTAssertEqual(composed.string, "看🌊乙丙丁")
        XCTAssertEqual(composed.selectedRange(), NSRange(location: 3, length: 0))

        let moved = try await insert(at: 1) { input in
            // The stored offset now falls inside the astronaut's UTF-16 sequence.
            input.insertText("👩‍🚀", replacementRange: NSRange(location: 0, length: 1))
            input.setSelectedRange((input.string as NSString).range(of: "乙丙"))
        }
        XCTAssertEqual(moved.string, "🌊乙丙丁")
        XCTAssertEqual(moved.selectedRange(), NSRange(location: 2, length: 2))

        let prefix = try await insert(at: 3) { $0.setSelectedRange(NSRange(location: 0, length: 2)) }
        XCTAssertTrue(prefix === moved)
        XCTAssertEqual(prefix.selectedRange(), NSRange(location: 0, length: 2))
        XCTAssertEqual(book.passages.first?.blocks.map(\.text), ["甲", "", "👩‍🚀", "", "🌊乙", "", "丙丁"])
        try await book.finish()
    }

    func testPhotoBatchKeepsOriginalPassageAndSavedFilesAfterRelock() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook(), day = WritingWindow().today
        library.attach(book)
        await library.open()
        let other = try await start(book, in: library, day: day)
        book.edit(other) { $0.blocks[0].text = "清晨" }
        try await book.finish()
        let target = try await start(book, in: library, day: day)
        let store = try XCTUnwrap(book.store)
        let startBlock = try XCTUnwrap(book.passages.last?.blocks.first)
        let otherBlock = try XCTUnwrap(book.passages.first?.blocks.first)
        let view = NSHostingView(rootView: DesktopSpread(book: book, store: store,
                                                        entry: try XCTUnwrap(book.page), active: true))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 620, height: 580),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        try await waitForPage { book.editor?.source.id == startBlock.id && book.focusBlock == nil }
        let input = try XCTUnwrap(text(in: view, block: otherBlock.id))

        let photo = root.appending(path: "sample.png"), bytes = try samplePNG()
        try bytes.write(to: photo)
        var copied: [MediaFile] = []
        let began = Date()
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: -12_600))
        let batch = try XCTUnwrap(book.importPhotos([photo, photo, photo], zone: zone) { url, media, access in
            // Keep typing elsewhere while the first file is still arriving.
            if copied.isEmpty {
                XCTAssertTrue(window.makeFirstResponder(input))
                input.insertText("有雨", replacementRange: NSRange(location: 2, length: 0))
            }
            let draft = try await store.entry(day)
            XCTAssertEqual(draft?.media, copied)
            let file = try await DesktopMedia.importPhoto(url, into: media, access: access)
            copied.append(file)
            if copied.count == 3 {
                media.session.lock()
                media.session.activate(nil)
            }
            return file
        })
        let submitted = Date()
        await batch.value
        let draft = try await store.entry(day)
        let part = try XCTUnwrap(draft?.passages.first { $0.id == target })
        XCTAssertEqual(copied.count, 3)
        XCTAssertEqual(part.media, Array(copied.prefix(2)))
        XCTAssertEqual(part.blocks.filter { $0.kind == .photo }.count, 1)
        XCTAssertTrue((began...submitted).contains(try XCTUnwrap(part.beganAt)))
        XCTAssertEqual(part.offsetSeconds, -12_600)
        XCTAssertEqual(draft?.passages.first { $0.id == other }?.plainText, "清晨有雨")
        XCTAssertEqual(book.anchor?.blockID, otherBlock.id)
        XCTAssertNil(book.focusBlock)
        XCTAssertTrue(window.firstResponder === input)
        XCTAssertEqual(input.selectedRange(), NSRange(location: 4, length: 0))
        XCTAssertFalse(store.media.hasActiveWrites)
        for file in part.media { XCTAssertEqual(try store.media.load(file), bytes) }
        let stale = try XCTUnwrap(copied.last)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.media.url(for: stale).path))
        try await book.finish()
    }

    func testReadingLineSurvivesNarrowingAndReopeningTheSpread() async throws {
        let book = DesktopBook(), part = UUID()
        let block = DiaryBlock(text: String(repeating: "海风越过很长的防波堤。自行车铃响了一声。", count: 115))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 720, height: 520),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = NSHostingView(rootView: AnyView(Color.clear))
        window.contentView = view
        defer { window.contentView = nil }
        var line: Int?
        for width: CGFloat in [620, 292, 620] {
            view.rootView = AnyView(ScrollView {
                DesktopInk(book: book, passage: part, block: block, editing: false).frame(width: width)
            }.frame(width: width, height: 480))
            view.layoutSubtreeIfNeeded()
            await Task.yield()
            view.layoutSubtreeIfNeeded()
            let ink = try XCTUnwrap(text(in: view))
            let scroll = try XCTUnwrap(ink.enclosingScrollView)
            let container = try XCTUnwrap(ink.textContainer)
            let layout = try XCTUnwrap(ink.layoutManager)
            if line == nil {
                scroll.contentView.scroll(to: .init(x: 0, y: 810))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            let point = CGPoint(x: ink.bounds.midX, y: ink.visibleRect.minY + 64)
            let current = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
            if let line { XCTAssertLessThan(abs(current - line), 35) }
            else { XCTAssertGreaterThan(current, 200); line = current }
        }
    }

    func testLockedCloseReleasesOnlyThePersistedDraft() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: 0))
        let (library, book, store) = try await protectedWindow(lock)
        defer { library.detach(book) }
        let day = WritingWindow().today
        let id = try await start(book, in: library, day: day)
        book.edit(id) { $0.blocks[0].text = "已存的字" }
        await library.lockNow()
        let saved = await book.saveForClose()
        XCTAssertTrue(saved)
        XCTAssertNil(library.writer)
        XCTAssertNil(lock.access.openID)
        try await lock.unlock(password: "654321")
        let next = try await start(book, in: library, day: day)
        XCTAssertEqual(book.passages.first?.plainText, "已存的字")
        let other = try JournalDatabase(folder: library.root, key: lock.access.read(), role: .maintenance)
        try other.execute("BEGIN IMMEDIATE")
        book.edit(next) { $0.blocks[0].text = "未能存下的字" }
        await library.lockNow()
        try other.execute("ROLLBACK")
        other.close()
        let held = await book.saveForClose()
        XCTAssertFalse(held)
        XCTAssertTrue(book.needsUnlockToClose && book.editing && library.writer === book)
        XCTAssertEqual(book.passages.last?.plainText, "未能存下的字")
        try await lock.unlock(password: "654321")
        XCTAssertFalse(book.needsUnlockToClose)
        let retried = await book.saveForClose()
        XCTAssertTrue(retried)
        let kept = try await store.entry(day)
        XCTAssertEqual(kept?.passages.map(\.plainText), ["已存的字", "未能存下的字"])
    }

    func testCloseChecksNewOriginalsWithoutPreparingAReader() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: 0))
        let (library, book, store) = try await protectedWindow(lock)
        defer { library.detach(book) }
        let day = WritingWindow().today
        let old = MediaFile(name: "旧图.png", width: 7, height: 5)
        let added = MediaFile(name: "新图.png", width: 7, height: 5)
        let ticket = try await store.begin(day)
        let prior = Passage(beganAt: .now, blocks: [DiaryBlock(kind: .photo, assets: [old])])
        _ = try await store.save([prior], in: ticket, revision: 1, mode: .finish)
        let id = try await start(book, in: library, day: day)
        book.edit(id) { $0.blocks = [DiaryBlock(kind: .drawing, assets: [added])] }
        try await DesktopFirstScreen.$beforeDecode.withValue({ _ in XCTFail("关窗不应解码阅读首屏") }) {
            let failed = await book.saveForClose()
            XCTAssertFalse(failed)
            XCTAssertTrue(book.editing && library.writer === book)
            await book.flush()
            let stored = try await store.entry(day)
            XCTAssertEqual(stored?.media, [old, added])
            await library.lockNow()
            let held = await book.saveForClose()
            XCTAssertFalse(held)
            XCTAssertTrue(book.needsUnlockToClose)
            try await lock.unlock(password: "654321")
            let retried = await book.saveForClose()
            XCTAssertFalse(retried)
            XCTAssertTrue(book.notice?.contains("完成") == true)
            XCTAssertTrue(book.editing && library.writer === book)
            try store.media.save(samplePNG(), as: added)
            let closed = await book.saveForClose()
            XCTAssertTrue(closed)
        }
        let saved = try await store.entry(day)
        XCTAssertEqual(saved?.media, [old, added])
        XCTAssertNil(book.firstScreen)
        XCTAssertNil(library.writer)

        // The writer can also deliberately finish with an already saved reference.
        let next = try await start(book, in: library, day: day)
        let missing = MediaFile(name: "待补.png", width: 7, height: 5)
        book.edit(next) { $0.blocks = [DiaryBlock(kind: .photo, assets: [missing])] }
        let closed = await book.saveForClose()
        XCTAssertFalse(closed)
        await book.flush()
        try await book.finish()
        XCTAssertEqual(book.page?.media, [old, added, missing])
        XCTAssertNil(library.writer)
    }

    func testWritingRequestRestoresHiddenEditorAndSelection() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let writer = DesktopBook(), reader = DesktopBook()
        library.attach(writer)
        library.attach(reader)
        defer { library.detach(reader); library.detach(writer) }
        await library.open()
        let store = try XCTUnwrap(library.store), days = WritingWindow()
        let prior = try await store.begin(days.yesterday)
        _ = try await store.save([Passage(blocks: [DiaryBlock(text: "参照")])], in: prior, revision: 1, mode: .finish)
        writer.pin(days.yesterday, in: store)
        try await waitForPage { writer.reference != nil }
        _ = try await start(writer, in: library, day: days.today)
        let view = NSHostingView(rootView: DesktopSpread(book: writer, store: store, entry: try XCTUnwrap(writer.page), active: true))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 853, height: 620),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        try await waitForPage { writer.editor != nil && writer.focusBlock == nil }
        let input = try XCTUnwrap(writer.editor), range = NSRange(location: 1, length: 1)
        input.insertText("甲乙丙", replacementRange: input.selectedRange())
        input.setSelectedRange(range)
        writer.showingReference = true
        try await waitForPage { !input.pageActive && window.firstResponder !== input }
        XCTAssertFalse(writer.writingVisible)
        XCTAssertFalse(writer.canInsertMedia)
        writer.choosePhotos()
        XCTAssertNil(writer.photoSelection)
        XCTAssertNil(writer.importPhotos([library.root.appending(path: "隐藏时拖放.png")]))
        try await writer.finish()
        XCTAssertTrue(writer.editing)
        window.setContentSize(.init(width: 854, height: 620))
        try await waitForPage { writer.canInsertMedia && window.firstResponder === input }
        XCTAssertEqual(input.selectedRange(), range)
        window.setContentSize(.init(width: 853, height: 620))
        try await waitForPage { !writer.writingVisible && window.firstResponder !== input }
        reader.compose(in: library)
        try await waitForPage { writer.writingVisible && window.firstResponder === input }
        XCTAssertEqual(input.selectedRange(), range)
        XCTAssertTrue(writer.comparing && writer.canInsertMedia)
        input.insertText("丁", replacementRange: input.selectedRange())
        XCTAssertEqual(writer.passages.last?.plainText, "甲丁丙")
        try await writer.finish()
    }

    func testWindowClaimAndImmediateCloseBeforeDebounce() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let writer = DesktopBook(), reader = DesktopBook()
        library.attach(reader)
        library.attach(writer)
        await library.open()
        let day = WritingWindow().today
        let id = try await start(writer, in: library, day: day)
        reader.compose(in: library, day: day)
        XCTAssertTrue(library.writer === writer)
        XCTAssertFalse(reader.editing)
        XCTAssertFalse(library.claim(reader, writing: false))
        writer.edit(id) { $0.blocks[0].text = "窗沿有一点雨。" }
        var secondClose: Task<Bool, Never>?
        let closed = await DraftProgress.$didCommit.withValue({
            XCTAssertTrue(writer.busy && writer.canClose)
            XCTAssertNil(secondClose)
            secondClose = Task { await writer.saveForClose() }
        }) { await writer.saveForClose() }
        let joined = await secondClose?.value
        XCTAssertTrue(closed && joined == true)
        library.detach(writer)
        XCTAssertNil(library.writer)
        let second = try await start(reader, in: library, day: day)
        XCTAssertEqual(reader.passages.first?.plainText, "窗沿有一点雨。")
        reader.edit(second) { $0.blocks[0].text = "天放晴了。" }
        try await reader.finish()
        let fresh = try JournalStore(folder: root)
        let persisted = try await fresh.entry(day)
        XCTAssertEqual(persisted?.passages.map(\.plainText), ["窗沿有一点雨。", "天放晴了。"])
    }

    func testRefreshPreservesVisibleSideAndValidatesHeldPreview() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook(), other = DesktopBook()
        library.attach(book)
        library.attach(other)
        await library.open()
        let store = try XCTUnwrap(library.store)
        let window = WritingWindow(), day = window.today, pinned = window.yesterday
        func append(_ line: String, to day: Day) async throws {
            let edit = try await store.begin(day)
            let parts = edit.entry.passages + [Passage(blocks: [DiaryBlock(text: line)])]
            _ = try await store.save(parts, in: edit, revision: 1, mode: .finish)
        }
        try await append("昨天收起的伞。", to: pinned)
        try await append("又下雨了。", to: day)
        book.pin(pinned, in: store)
        book.read(day, in: store)
        other.preview(day, in: store)
        try await waitForPage { book.comparing && other.peek?.day == day }
        book.showingReference = true
        try await append("下午放晴了。", to: day)
        await library.refresh()
        XCTAssertEqual(book.page?.passages.count, 2)
        XCTAssertTrue(book.showingReference)
        XCTAssertEqual(book.reference?.day, pinned)
        XCTAssertEqual(other.peek?.passages.count, 2)

        // Return can arrive before the next library notification.
        try await append("晚霞落在窗台。", to: day)
        other.read(day, in: store)
        try await waitForPage { other.page?.day == day }
        XCTAssertEqual(other.page?.passages.count, 3)
        let deletion = try await store.begin(day)
        try await store.remove(deletion)
        library.publish(JournalEntry(day: day), from: other)
        XCTAssertEqual(book.page?.day, pinned)
        XCTAssertNil(book.reference)
        await library.refresh()
        XCTAssertEqual(book.page?.day, pinned)
        XCTAssertNil(other.page)
    }

    func testDeleteNeedsCurrentConfirmationAfterUnlockOrCancellation() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: 0))
        let (library, book, store) = try await protectedWindow(lock)
        defer { library.detach(book) }
        let day = WritingWindow().today
        let id = try await start(book, in: library, day: day)
        book.edit(id) { $0.blocks[0].text = "只删这一天" }
        await book.flush()
        book.requestRemoval(discard: false)
        let before = try XCTUnwrap(book.removal)
        await library.lockNow()
        XCTAssertNil(book.removal)
        try await lock.unlock(password: "654321")
        book.requestRemoval(discard: false)
        let cancelled = try XCTUnwrap(book.removal)
        book.finishRemoval(cancelled, confirmed: false)
        book.requestRemoval(discard: false)
        let current = try XCTUnwrap(book.removal)
        book.finishRemoval(before, confirmed: true)
        book.finishRemoval(cancelled, confirmed: true)
        XCTAssertEqual(book.removal, current)
        let kept = try await store.entry(day)
        XCTAssertEqual(kept?.passages.first?.plainText, "只删这一天")
        book.finishRemoval(current, confirmed: true)
        try await waitForPage { !book.editing && !book.busy }
        let removed = try await store.entry(day)
        XCTAssertTrue(removed?.isEmpty ?? true)
    }

    func testCloseCannotOverwriteANewerSavedPage() async throws {
        let lock = PrivacyLock(storage: try MemoryCredentials(minutes: 0))
        let (library, book, _) = try await protectedWindow(lock)
        defer { library.detach(book) }
        let day = WritingWindow().today
        let id = try await start(book, in: library, day: day)
        let other = try JournalStore(folder: library.root, access: VaultSession(lock.access.read()))
        let ticket = try await other.begin(day)
        let remote = Passage(beganAt: .now, blocks: [DiaryBlock(text: "稍后落下的新稿")])
        _ = try await other.save([remote], in: ticket, revision: 1, mode: .finish)
        book.edit(id) { $0.blocks[0].text = "旧窗未存的那一行" }
        let approved = await book.saveForClose()
        XCTAssertFalse(approved)
        XCTAssertTrue(book.conflicted)
        XCTAssertTrue(book.editing)
        XCTAssertEqual(book.passages.last?.plainText, "旧窗未存的那一行")
        book.requestRemoval(discard: true)
        let before = try XCTUnwrap(book.removal)
        await library.lockNow()
        XCTAssertNil(book.removal)
        book.finishRemoval(before, confirmed: true)
        let locked = await book.saveForClose()
        XCTAssertFalse(locked)
        XCTAssertTrue(book.needsUnlockToClose)
        try await lock.unlock(password: "654321")
        XCTAssertEqual(book.passages.last?.plainText, "旧窗未存的那一行")
        book.requestRemoval(discard: true)
        book.finishRemoval(try XCTUnwrap(book.removal), confirmed: true)
        try await waitForPage { !book.editing && !book.busy }
        let kept = try await other.entry(day)
        XCTAssertEqual(kept?.passages.map(\.plainText), ["稍后落下的新稿"])
        XCTAssertNil(library.writer)
    }

    private func preview(_ blocks: [DiaryBlock], term: String) throws -> DesktopSearchPreview {
        let passage = Passage(blocks: blocks)
        let entry = JournalEntry(day: Day(.now), passages: [passage])
        var search = SearchDay(key: entry.day.description, query: JournalQuery(term), media: .all,
                               ordinary: 0, additional: 0)
        try search.consider(passage.plainText, part: 0, late: false, simple: false)
        let match = try XCTUnwrap(search.result())
        return try XCTUnwrap(DesktopSearchPreview(match, in: entry))
    }

    func testPreviewMarksOnlySourceCharactersAcrossCaptionsAndGaps() throws {
        let first = DiaryBlock(text: "雨过天晴。\r\n👩‍👧一起走到桥")
        let caption = DiaryBlock(kind: .photo, text: "边的Cafe\u{301}，洗了个脚。", assets: [MediaFile(name: "桥.jpg")])
        let blocks = [first, DiaryBlock(), caption]
        let phrase = try preview(blocks, term: "“桥\n边”")
        XCTAssertEqual(phrase.firstBlock, first.id)
        XCTAssertEqual(phrase.marks[first.id], [(first.text as NSString).range(of: "桥")])
        XCTAssertEqual(phrase.marks[caption.id], [NSRange(location: 0, length: 1)])
        let nearby = try preview(blocks, term: "洗脚")
        XCTAssertEqual(nearby.firstBlock, caption.id)
        XCTAssertNil(nearby.marks[first.id])
        let ns = caption.text as NSString
        XCTAssertEqual(nearby.marks[caption.id], [ns.range(of: "洗"), ns.range(of: "脚")])
        let decorated = try preview(blocks, term: "CAFE")
        XCTAssertEqual(decorated.marks[caption.id], [ns.range(of: "Cafe\u{301}")])
        XCTAssertEqual(decorated.render(caption).string, caption.text)
    }

    func testLongPreviewBringsTheMarkedLineIntoViewWithoutRewritingBlankLines() async throws {
        let original = String(repeating: "街角有一家面包店。\n\n", count: 60) + "只有末班车还亮着灯。\n\n" +
            String(repeating: "一路走回去。\n", count: 40)
        let block = DiaryBlock(text: original)
        let hit = try preview([block], term: "末班车")
        let store = try JournalStore(folder: isolatedRoot())
        let entry = JournalEntry(day: Day(.now), passages: [hit.passage])
        let page = DesktopPage(book: DesktopBook(), store: store, entry: entry,
                               size: CGSize(width: 480, height: 460), role: .preview, active: true, hit: hit)
        let view = NSHostingView(rootView: page.frame(width: 480, height: 460))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 480, height: 460),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        await Task.yield()
        view.layoutSubtreeIfNeeded()
        let ink = try XCTUnwrap(text(in: view))
        let scroll = try XCTUnwrap(ink.enclosingScrollView)
        XCTAssertFalse(scroll.hasVerticalScroller)
        let layout = try XCTUnwrap(ink.layoutManager)
        let index = (original as NSString).range(of: "末班车").location
        let glyph = layout.glyphIndexForCharacter(at: index)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        XCTAssertTrue(ink.visibleRect.contains(CGPoint(x: 1, y: line.midY)), "\(ink.visibleRect) / \(line)")
        XCTAssertEqual(ink.string, original)
        XCTAssertLessThan(line.minY / 60, 54)
        XCTAssertEqual(ink.textStorage?.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor, InkTone.gold.color)
        XCTAssertFalse(ink.isEditable)
        let article = JournalTypography.page(block, editing: false)
        XCTAssertNotEqual(article.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor, InkTone.gold.color)
        let blank = (original as NSString).range(of: "\n\n").location + 1
        let style = try XCTUnwrap(article.attribute(.paragraphStyle, at: blank, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(style.maximumLineHeight, 0)
        XCTAssertLessThan(style.maximumLineHeight, 18)
    }

    func testNewPageSelectionInvalidatesOldImagesAndTextActions() async throws {
        let root = try isolatedRoot(), day = WritingWindow().today, other = WritingWindow().yesterday
        let original = Passage(beganAt: .now, blocks: [DiaryBlock(text: "原页")])
        let missing = MediaFile(name: "路口.png", width: 7, height: 5)
        var draft = original
        draft.blocks = [DiaryBlock(kind: .photo, text: "另存页", assets: [missing])]
        var entry = JournalEntry(day: day, passages: [original])
        entry.seal(at: .now)
        entry.late = [draft]
        let db = try JournalDatabase(folder: root)
        try db.put(entry)
        try db.put(JournalEntry(day: other, passages: [draft]))
        db.close()
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        let store = try XCTUnwrap(library.store)
        book.preview(other, in: store)
        try await waitForPage { book.peek?.day == other }
        DesktopFirstScreen.$beforeDecode.withValue({ _ in
            throw JournalFailure.storage("暂读后打开失败")
        }) { book.read(other, in: store) }
        try await waitForPage { book.notice != nil }
        book.notice = nil
        XCTAssertNil(book.peek)
        DesktopFirstScreen.$beforeDecode.withValue({ _ in
            book.showThemes()
            throw JournalFailure.storage("已离开阅读")
        }) { book.read(other, in: store) }
        try await waitForPage { book.choosingTheme }
        XCTAssertNil(book.notice)
        XCTAssertNil(book.page)
        book.choosingTheme = false

        book.read(day, in: store)
        try await waitForPage { book.page?.day == day }
        DesktopFirstScreen.$beforeDecode.withValue({ _ in
            DesktopFirstScreen.$beforeDecode.withValue(nil) { book.switchPage(reference: false) }
        }) { book.read(other, in: store) }
        try await waitForPage { book.late && book.textOption != nil }
        XCTAssertEqual(book.page?.day, day)
        XCTAssertEqual(book.firstScreen?.unavailable, [missing.id])
        let old = try XCTUnwrap(book.textOption)
        book.switchPage(reference: false)
        try await waitForPage { !book.late }
        old()
        await Task.yield()
        XCTAssertFalse(book.textOnly)
        XCTAssertNil(book.firstScreen)
        XCTAssertNil(book.textOption)
        XCTAssertEqual(book.page?.day, day)

        // A library refresh doesn't invalidate a still-matching target.
        DesktopFirstScreen.$beforeDecode.withValue({ _ in await library.refresh() }) {
            book.read(other, in: store)
        }
        try await waitForPage { book.page?.day == other }
        let valid = try XCTUnwrap(book.textOption)
        await library.refresh()
        valid()
        try await waitForPage { book.textOnly }
        XCTAssertEqual(book.page?.day, other)
        book.read(day, in: store)
        try await waitForPage { book.page?.day == day }
        book.read(other, in: store)
        try await waitForPage { book.textOption != nil }
        let stale = try XCTUnwrap(book.textOption)
        let update = try await store.begin(other)
        let fresh = try await store.save([draft, Passage(blocks: [DiaryBlock(text: "新加的一段")])], in: update, revision: 1, mode: .finish)
        await library.refresh()
        XCTAssertNil(book.textOption)
        stale()
        await Task.yield()
        XCTAssertFalse(book.textOnly)
        XCTAssertEqual(book.page, fresh)

        book.searchHistory()
        book.selectedResult = other
        DesktopFirstScreen.$beforeDecode.withValue({ _ in
            book.selectedResult = day
        }) { book.read(other, in: store) }
        try await waitForPage { book.selectedResult == day }
        XCTAssertTrue(book.searching)
        XCTAssertNil(book.page)
    }

    func testReferenceKeepsMatchedVersionAndSkipsItsDayWhenTurning() async throws {
        let root = try isolatedRoot()
        let recent = try XCTUnwrap(Day("2024-06-13"))
        let held = try XCTUnwrap(Day("2024-06-12"))
        let early = try XCTUnwrap(Day("2024-06-11"))
        do {
            let db = try JournalDatabase(folder: root)
            for day in [recent, held, early] {
                let at = day.date(in: .gmt)
                let part = Passage(beganAt: at, blocks: [DiaryBlock(text: "海边的长椅。")])
                var entry = JournalEntry(day: day, passages: [part])
                entry.seal(at: at.addingTimeInterval(60))
                if day == held {
                    entry.late = [Passage(beganAt: at, blocks: [DiaryBlock(text: "木槿开了。")])]
                }
                try db.put(entry)
            }
        }
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        let store = try XCTUnwrap(library.store)
        book.searchHistory()
        let results = try await store.matches("木槿")
        let hit = try XCTUnwrap(results.first)
        XCTAssertTrue(hit.late)
        book.pin(hit.id, in: store, late: hit.late)
        try await waitForPage { book.reference?.day == held }
        XCTAssertTrue(book.referenceLate)
        book.read(recent, in: store)
        try await waitForPage { book.page?.day == recent }
        book.showingReference = true
        book.step(1)
        try await waitForPage { book.page?.day == early }
        XCTAssertTrue(book.comparing)
        XCTAssertFalse(book.showingReference)
        XCTAssertTrue(book.referenceLate)
        book.unpin()
        XCTAssertFalse(book.referenceLate)

        book.read(held, in: store, late: true)
        try await waitForPage { book.page?.day == held }
        book.pin(held, in: store)
        XCTAssertNil(book.page)
        XCTAssertTrue(book.referenceLate)
        var changed = try XCTUnwrap(book.reference)
        changed.late = []
        book.receive(changed)
        XCTAssertFalse(book.referenceLate)
        XCTAssertEqual(book.reference, changed)
        book.read(held, in: store)
        try await waitForPage { book.page?.day == held }
        XCTAssertNil(book.reference)
        XCTAssertEqual(book.readingDays, [recent, held, early])
    }

    func testReopeningSearchFocusesTheRetainedFieldOnlyWhileSearching() async throws {
        let library = DesktopLibrary(root: try isolatedRoot(), lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        book.searchHistory()
        let search = DesktopSearch(book: book, store: try XCTUnwrap(library.store), revision: library.revision)
        let view = NSHostingView(rootView: search)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 920, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        func focused() -> Bool {
            view.layoutSubtreeIfNeeded()
            guard let editor = window.firstResponder as? NSTextView else { return false }
            return DesktopSearch.owns(editor)
        }
        try await waitForPage { focused() }

        // Keep the field mounted as it would be during the transition back to the sky.
        book.searching = false
        XCTAssertTrue(window.makeFirstResponder(nil))
        book.searchHistory()
        view.layoutSubtreeIfNeeded()
        book.searching = false
        await Task.yield()
        XCTAssertFalse(focused())
        book.searchHistory()
        try await waitForPage { focused() }
    }

    func testSearchPreviewRejectsStaleDraftAfterFirstHitMoves() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let day = try XCTUnwrap(Day("2026-12-26"))
        let at = day.date(in: .gmt).addingTimeInterval(43200)
        let edit = try await store.begin(day, at: at, zone: .gmt)
        var first = Passage(blocks: [DiaryBlock(text: "雨停了。")])
        let last = Passage(blocks: [DiaryBlock(text: "公园门口那张长椅。")])
        _ = try await store.save([first, last], in: edit, revision: 1, mode: .draft, at: at, zone: .gmt)
        let oldResults = try await store.matches("长椅")
        let hit = try XCTUnwrap(oldResults.first)
        let request = try XCTUnwrap(SearchRequest(term: "长椅", filter: .all, dates: nil, revision: 0,
                                                  access: store.media.session.openID))
        let preview = try await store.previewEntry(for: hit, request: request)
        XCTAssertEqual(hit.passage(in: try XCTUnwrap(preview))?.id, last.id)
        // The old index is still in range, and the old passage still matches.
        first.blocks = [DiaryBlock(text: "先在长椅边等雨停。")]
        _ = try await store.save([first, last], in: edit, revision: 2, mode: .finish, at: at, zone: .gmt)
        let stale = try await store.previewEntry(for: hit, request: request)
        XCTAssertNil(stale)
        let results = try await store.matches("长椅")
        let current = try XCTUnwrap(results.first)
        let page = try await store.previewEntry(for: current, request: request)
        XCTAssertEqual(current.passage(in: try XCTUnwrap(page))?.id, first.id)
    }

    func testAnniversaryFollowsOnlyMatchingYearsAndReturnsToItsSource() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let book = DesktopBook()
        library.attach(book)
        await library.open()
        let store = try XCTUnwrap(library.store)
        let today = Day(.now)
        let days = (1...12).compactMap {
            Day(String(format: "%04d-%02d-%02d", today.year - $0, today.month, today.number))
        }
        let first = try XCTUnwrap(days.first), prior = try XCTUnwrap(days.dropFirst().first)
        let between = Day(first.date(in: .gmt).addingTimeInterval(-86400), zone: .gmt)
        for day in [prior, between, first] {
            let at = day.date(in: .gmt).addingTimeInterval(43200)
            let edit = try await store.begin(day, at: at, zone: .gmt)
            let part = Passage(beganAt: at, blocks: [DiaryBlock(text: "又到了这一天。")])
            _ = try await store.save([part], in: edit, revision: 1, mode: .finish, at: at, zone: .gmt)
        }
        await library.refresh()
        func expect(_ day: Day) async throws {
            let end = ContinuousClock.now + .seconds(2)
            while book.page?.day != day && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(book.page?.day, day)
        }
        book.read(first, in: store, anniversary: today)
        try await expect(first)
        XCTAssertEqual(library.history.visited, today)
        book.step(1)
        try await expect(prior)
        book.home()
        XCTAssertTrue(book.menu)
        XCTAssertNil(book.focus)
        book.searchHistory()
        book.pin(prior, in: store)
        try await waitForPage { book.reference?.day == prior }
        book.read(first, in: store, anniversary: today)
        try await expect(first)
        XCTAssertEqual(book.readingDays, [first])
        book.home()
        XCTAssertTrue(book.searching)
        XCTAssertFalse(book.menu)
        library.detach(book)
        XCTAssertNil(library.history.visited)
        let marks = try await store.skyHistory(today: today)
        XCTAssertEqual(marks.1, today)
    }

    func testReferenceImagesStayWithTheirPageAcrossResizeSwitchAndUnpin() async throws {
        let root = try isolatedRoot()
        let day = WritingWindow().today, held = WritingWindow().yesterday
        let first = MediaFile(name: "石桥.png", width: 7, height: 5)
        let second = MediaFile(name: "桥下.png", width: 7, height: 5)
        let original = Passage(beganAt: .now, blocks: [DiaryBlock(kind: .photo, assets: [first])])
        var reference = JournalEntry(day: held, passages: [original])
        reference.seal(at: .now)
        reference.late = [Passage(beganAt: .now, blocks: [DiaryBlock(kind: .photo, assets: [second])])]
        let db = try JournalDatabase(folder: root)
        try db.put(reference)
        try db.put(JournalEntry(day: day, passages: [Passage(blocks: [DiaryBlock(text: "又经过这里。")])]))
        db.close()
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 853, height: 540),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let book = DesktopBook()
        book.window = window
        library.attach(book)
        defer { library.detach(book) }
        await library.open()
        let store = try XCTUnwrap(library.store)
        let access = try XCTUnwrap(store.media.session.openID)
        let bytes = try samplePNG()
        for file in [first, second] { try store.media.save(bytes, as: file) }
        XCTAssertEqual(book.paper(for: day, page: .original).size.height, 540)
        book.pin(held, in: store)
        try await waitForPage { book.reference?.day == held }
        let narrow = CGSize(width: 853, height: 540 - DesktopPaper.pageSwitchHeight)
        XCTAssertEqual(book.paper(for: day, page: .writing).size, narrow)
        XCTAssertEqual(book.paper(for: held, page: .original, paired: true).size, narrow)
        XCTAssertNil(book.referenceImages)
        DesktopFirstScreen.$beforeDecode.withValue({ file in
            XCTAssertNil(book.page)
            XCTAssertEqual(file, first)
            window.setContentSize(.init(width: 854, height: 540))
        }) { book.read(day, in: store) }
        try await waitForPage { book.comparing }
        XCTAssertEqual(book.referenceImages?.paper.size, CGSize(width: 427, height: 540))
        let initial = try XCTUnwrap(book.referenceImages)
        XCTAssertNotNil(initial.image(first, access: access))
        DesktopFirstScreen.$beforeDecode.withValue({ file in
            XCTAssertEqual(file, second)
            XCTAssertFalse(book.referenceLate)
            XCTAssertTrue(book.referenceImages === initial)
        }) { book.switchPage(reference: true) }
        try await waitForPage { book.referenceLate }
        XCTAssertEqual(book.referenceImages?.paper.page, .additional)
        XCTAssertNotNil(book.referenceImages?.image(second, access: access))
        DesktopFirstScreen.$beforeDecode.withValue({ _ in book.unpin() }) { book.switchPage(reference: true) }
        try await waitForPage { book.reference == nil }
        XCTAssertNil(book.referenceImages)
        XCTAssertEqual(book.page?.day, day)
        XCTAssertFalse(book.late)
    }
}

#if DEBUG
extension WindowTests {
    func testPlaybackClaimsTheTapBeforeOpeningAndYieldsToLock() async throws {
        let root = try isolatedRoot()
        let vault = MediaVault(directory: root)
        let clip = MediaFile(name: "静音.m4a")
        let writer = try AVAudioFile(forWriting: vault.url(for: clip), settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000
        ])
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: 44_100))
        pcm.frameLength = pcm.frameCapacity
        let samples = try XCTUnwrap(pcm.floatChannelData?[0])
        for index in 0..<Int(pcm.frameLength) { samples[index] = 0 }
        try writer.write(from: pcm)
        writer.close()

        let a = DiaryPlayback(), b = DiaryPlayback()
        a.decodeOnly = true
        b.decodeOnly = true
        defer { a.stop(); b.stop() }
        let first = try XCTUnwrap(a.request(clip, in: vault, fraction: 0))
        XCTAssertTrue(a.canPause)
        let latest = try XCTUnwrap(b.request(clip, in: vault, fraction: 0.4))
        XCTAssertTrue(first.isCancelled)
        XCTAssertNil(a.fileID)
        // Closing the first window must leave the second reachable by the library lock.
        a.stop()
        await first.value
        await latest.value
        XCTAssertEqual(b.fileID, clip.id)
        XCTAssertEqual(b.progress, 0.4, accuracy: 0.001)
        XCTAssertFalse(b.canPause)
        XCTAssertNil(b.currentEngine)
        let library = DesktopLibrary(root: root, lock: PrivacyLock(storage: ClosedKeychain()))
        library.concealForLock()
        XCTAssertNil(b.fileID)
    }
}
#endif
