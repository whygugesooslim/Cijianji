import CryptoKit
import XCTest
@testable import Diary

final class MediaCipherTests: XCTestCase {
    func testAttachmentIsBoundToNameVersionAndPosition() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = MediaVault(directory: root, session: VaultSession(SymmetricKey(size: .bits256)))
        let clip = MediaFile(name: "片段.m4a"), other = MediaFile(name: "另一段.m4a")
        let url = vault.url(for: clip)
        let data = Data(repeating: 11, count: 2 * FileFrames.chunk)
        let input = try vault.temporaryURL(extension: "m4a")
        defer { vault.discardTemporary(input) }
        try data.write(to: input)
        try vault.commitTemporary(input, as: clip)
        XCTAssertFalse(FileManager.default.fileExists(atPath: input.path))
        XCTAssertEqual(try vault.load(clip), data)
        let first = try Data(contentsOf: url)
        XCTAssertNil(first.range(of: data.prefix(64)))
        try first.write(to: vault.url(for: other))
        XCTAssertThrowsError(try vault.load(other))
        try vault.save(data, as: clip)
        let next = try Data(contentsOf: url)
        XCTAssertNotEqual(first, next)
        let frame = FileFrames.chunk + 28
        let prefix = first.dropLast(frame)
        for broken in [Data(prefix), first + [1], prefix + next.suffix(frame), prefix + prefix.suffix(frame)] {
            try broken.write(to: url)
            XCTAssertThrowsError(try vault.load(clip))
        }
    }

    func testBackupReencryptsForAnotherLibrary() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let plain = MediaVault(directory: root.appending(path: "plain"))
        let library = MediaVault(directory: root.appending(path: "locked"), session: VaultSession(.init(size: .bits256)))
        let stage = MediaVault(directory: root.appending(path: "stage"), session: VaultSession(.init(size: .bits256)))
        let photo = MediaFile(name: "测试.png")
        let bytes = Data(repeating: 93, count: FileFrames.chunk + 3)
        try plain.save(bytes, as: photo)
        try plain.copyContents(to: library)
        let part = Passage(beganAt: .now, blocks: [DiaryBlock(kind: .photo, assets: [photo])])
        let entry = JournalEntry(day: Day(.now), passages: [part])
        let file = root.appending(path: "test.diary")
        try DiaryBackup.write(entries: [entry], media: library, password: "测试", to: file)
        XCTAssertEqual(try DiaryBackup.read(from: file, password: "测试", staging: stage), [entry])
        XCTAssertNil(try Data(contentsOf: stage.url(for: photo)).range(of: bytes.prefix(64)))
        XCTAssertThrowsError(try MediaVault(directory: stage.directory, session: library.session).load(photo))
        let restored = MediaVault(directory: root.appending(path: "restored"))
        try stage.copyContents(to: restored)
        XCTAssertEqual(try restored.load(photo), bytes)
    }
}
