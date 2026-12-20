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
        try DiaryBackup.write(count: 1, media: library, password: "测试", to: file) { _ in entry }
        let files = try DiaryBackup.read(from: file, password: "测试", staging: stage) { day in
            XCTAssertEqual(day, entry)
            return true
        }
        XCTAssertEqual(files, [stage.url(for: photo)])
        XCTAssertNil(try Data(contentsOf: stage.url(for: photo)).range(of: bytes.prefix(64)))
        XCTAssertThrowsError(try MediaVault(directory: stage.directory, session: library.session).load(photo))
        let restored = MediaVault(directory: root.appending(path: "restored"))
        try stage.copyContents(to: restored)
        XCTAssertEqual(try restored.load(photo), bytes)
    }

    func testRandomSliceReadsAndSecurityBoundaries() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = VaultSession(SymmetricKey(size: .bits256))
        let vault = MediaVault(directory: root, session: session)
        let file = MediaFile(name: "长段.m4a")
        let total = 3 * FileFrames.chunk + 131_072
        var raw = Data(count: total)
        raw.withUnsafeMutableBytes { buf in
            let ptr = buf.bindMemory(to: UInt8.self)
            for i in ptr.indices { ptr[i] = UInt8((i &* 31 + i / 4096) & 0xFF) }
        }
        try vault.save(raw, as: file)

        let reader = try vault.reader(for: file, maxCachedChunks: 2)
        defer { reader.close() }
        XCTAssertEqual(reader.mediaSize, UInt64(total))
        XCTAssertEqual(reader.chunkCount, 4)

        // Read across chunk 1 -> 2 boundary, then chunk 3 -> EOF, then chunk 0.
        let crossOffset = UInt64(FileFrames.chunk - 256)
        XCTAssertEqual(try reader.read(offset: crossOffset, count: 1024),
                       raw[Int(crossOffset)..<Int(crossOffset + 1024)])
        XCTAssertLessThanOrEqual(reader.cachedBytes, 2 * FileFrames.chunk)

        let tailOffset = UInt64(3 * FileFrames.chunk + 100_000)
        XCTAssertEqual(try reader.read(offset: tailOffset, count: 64_000),
                       raw[Int(tailOffset)..<total])
        XCTAssertEqual(try reader.chunk(0), raw[0..<FileFrames.chunk])
        XCTAssertLessThanOrEqual(reader.cachedBytes, 2 * FileFrames.chunk)

        reader.setCacheLimit(1)
        XCTAssertLessThanOrEqual(reader.cachedBytes, FileFrames.chunk)

        // Locking mid-session must reject subsequent slice reads immediately.
        session.lock()
        XCTAssertThrowsError(try reader.chunk(1))
        XCTAssertThrowsError(try vault.withImageSource(file) { _ in })

        // Re-activate and test tampering & swapped chunks.
        let freshKey = SymmetricKey(size: .bits256)
        let lockedRoot = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: lockedRoot) }
        let lockedSession = VaultSession(freshKey)
        let lockedVault = MediaVault(directory: lockedRoot, session: lockedSession)
        let pngBytes = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        // Append trailing metadata padding so encrypted image spans 2 chunks for middle-chunk tamper test.
        let padded = pngBytes + Data(repeating: 0, count: FileFrames.chunk)
        let img = MediaFile(name: "大图.png")
        try lockedVault.save(padded, as: img)
        let imgURL = lockedVault.url(for: img)
        let intact = try Data(contentsOf: imgURL)

        var flipped = intact
        let mid = FileFrames.headerLength + FileFrames.chunk + FileFrames.overhead + 64
        flipped[mid] ^= 0xFF
        try flipped.write(to: imgURL)
        XCTAssertThrowsError(try lockedVault.withImageSource(img) { source in
            _ = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        })

        // Swap chunk 0 and chunk 1 payloads on a multi-chunk file -> sequence AAD mismatch must fail.
        try lockedVault.save(raw, as: file)
        let originalBytes = try Data(contentsOf: lockedVault.url(for: file))
        let frameSpan = FileFrames.chunk + FileFrames.overhead
        var swapped = Data(originalBytes.prefix(FileFrames.headerLength))
        let c0 = originalBytes.subdata(in: FileFrames.headerLength..<(FileFrames.headerLength + frameSpan))
        let c1 = originalBytes.subdata(in: (FileFrames.headerLength + frameSpan)..<(FileFrames.headerLength + 2 * frameSpan))
        swapped.append(c1)
        swapped.append(c0)
        swapped.append(originalBytes.dropFirst(FileFrames.headerLength + 2 * frameSpan))
        try swapped.write(to: lockedVault.url(for: file))
        let badReader = try lockedVault.reader(for: file)
        defer { badReader.close() }
        XCTAssertThrowsError(try badReader.chunk(0))
    }
}
