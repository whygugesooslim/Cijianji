import CoreGraphics
import DiaryDomain
import Foundation
import ImageIO
import PDFKit
import UIKit
import XCTest
@testable import Diary

final class PDFTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testLongParagraphPaginatesAndPreservesPlaceAndDay() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let file = root.appending(path: "日记.pdf")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = "出门前记得带伞。\n\n" + String(repeating: "傍晚沿着海岸散步，带了一壶热茶。", count: 120)
            + "最后一段话写在海边。"
        let part = Passage(beganAt: start, offsetSeconds: 7200, city: "开普敦", place: "长街的咖啡店",
                           blocks: [DiaryBlock(text: text)])
        let heading = NSAttributedString(string: "归途", attributes: [.font: UIFont.boldSystemFont(ofSize: 23)])
        let data = try heading.data(from: NSRange(location: 0, length: heading.length),
                                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let flush = NSMutableParagraphStyle()
        flush.alignment = .justified
        let line = NSAttributedString(string: "窗前的花开了。", attributes: [
            .font: UIFont.systemFont(ofSize: 15.5), .paragraphStyle: flush
        ])
        let lineData = try line.data(from: NSRange(location: 0, length: line.length),
                                     documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let next = Passage(beganAt: start.addingTimeInterval(86_400),
                           blocks: [DiaryBlock(text: heading.string, legacyRTF: data), DiaryBlock(text: "清晨坐车回家。"),
                                    DiaryBlock(text: line.string, legacyRTF: lineData),
                                    DiaryBlock(text: "月光", styles: [TextRun(start: 0, length: 2, paragraph: .title,
                                                                               tone: .gold, bold: true, underline: true)]),
                                    DiaryBlock(text: "江边", styles: [TextRun(start: 0, length: 2, flush: true)]),
                                    DiaryBlock(text: "远山", styles: [TextRun(start: 0, length: 2, size: 23)]),
                                    DiaryBlock(text: "晚风", legacyRTF: Data([0xff]))])
        let entries = [JournalEntry(day: Day(start), passages: [part]),
                       JournalEntry(day: Day(start.addingTimeInterval(86_400)), passages: [next])]
        try DiaryPDF.write(count: entries.count, media: MediaVault(directory: root), to: file) { entries[$0] }
        let pdf = try XCTUnwrap(PDFDocument(url: file))
        XCTAssertGreaterThan(pdf.pageCount, 3)
        let first = try XCTUnwrap(pdf.page(at: 0))
        let frame = first.bounds(for: .mediaBox)
        XCTAssertEqual(frame.width, 419.53, accuracy: 0.5)
        XCTAssertEqual(frame.height, 595.28, accuracy: 0.5)
        let opening = try XCTUnwrap(pdf.findString("出门", withOptions: []).first)
        XCTAssertEqual(opening.bounds(for: first).minX, 76, accuracy: 3)
        let content = try XCTUnwrap(pdf.string).filter { !$0.isWhitespace }
        XCTAssertEqual(content.components(separatedBy: "热茶").count, 121)
        XCTAssertTrue(content.contains("最后一段话写在海边"))
        XCTAssertTrue(content.contains(part.signature.filter { !$0.isWhitespace }))
        XCTAssertTrue(content.contains("长街的咖啡店"))
        let last = try XCTUnwrap(pdf.page(at: pdf.pageCount - 1))
        let title = try XCTUnwrap(pdf.findString("归途", withOptions: []).first)
        let body = try XCTUnwrap(pdf.findString("清晨坐车回家", withOptions: []).first)
        XCTAssertGreaterThan(title.bounds(for: last).height, body.bounds(for: last).height * 1.2)
        let aligned = try XCTUnwrap(pdf.findString("窗前", withOptions: []).first)
        XCTAssertEqual(body.bounds(for: last).minX - aligned.bounds(for: last).minX, 23, accuracy: 2)
        let newTitle = try XCTUnwrap(pdf.findString("月光", withOptions: []).first)
        XCTAssertEqual(newTitle.bounds(for: last).height, title.bounds(for: last).height, accuracy: 1)
        let newFlush = try XCTUnwrap(pdf.findString("江边", withOptions: []).first)
        XCTAssertEqual(newFlush.bounds(for: last).minX, aligned.bounds(for: last).minX, accuracy: 1)
        let large = try XCTUnwrap(pdf.findString("远山", withOptions: []).first)
        XCTAssertEqual(large.bounds(for: last).minX - aligned.bounds(for: last).minX, 2 * 23 * 11.5 / 15.5, accuracy: 2)
        let fallback = try XCTUnwrap(pdf.findString("晚风", withOptions: []).first)
        XCTAssertEqual(fallback.bounds(for: last).minX, body.bounds(for: last).minX, accuracy: 1)
    }

    func testMediaPagesAndLateNotesRemainDistinct() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let vault = MediaVault(directory: root, session: VaultSession(.init(size: .bits256)))
        let url = root.appending(path: "声音和照片.pdf")
        defer { try? FileManager.default.removeItem(at: root) }
        let photos = [MediaFile(name: "a.png"), MediaFile(name: "b.png")]
        let sketch = MediaFile(name: "手绘.png")
        let sound = MediaFile(name: "录音.m4a", duration: 75, waveform: [0.1, 0.7, 0.5, 0.3])
        let png = try sampleImage()
        for item in photos + [sketch] { try vault.save(png, as: item) }
        try vault.save(Data([1]), as: sound)
        let original = Passage(beganAt: start, blocks: [
            DiaryBlock(kind: .photo, text: "日暮的渡口", assets: photos), DiaryBlock(kind: .audio, assets: [sound])
        ])
        let late = Passage(beganAt: start.addingTimeInterval(10),
                           blocks: [DiaryBlock(text: "路上画的"), DiaryBlock(kind: .drawing, text: "岸边的树", assets: [sketch])])
        let item = JournalEntry(day: Day(start), passages: [original], sealedAt: start, late: [late])
        let progress = Progress(totalUnitCount: 2)
        try DiaryPDF.write(count: 1, media: vault, to: url, progress: progress) { _ in item }
        XCTAssertEqual(progress.completedUnitCount, 1)
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(pdf.pageCount, 2)
        let first = try XCTUnwrap(pdf.page(at: 0)?.string).filter { !$0.isWhitespace }
        let last = try XCTUnwrap(pdf.page(at: 1)?.string).filter { !$0.isWhitespace }
        XCTAssertTrue(first.contains("1:15"))
        let captions = pdf.findString("日暮的渡口", withOptions: [])
        XCTAssertEqual(captions.count, 1)
        let opening = try XCTUnwrap(pdf.page(at: 0))
        XCTAssertEqual(try XCTUnwrap(captions.first).bounds(for: opening).midX,
                       opening.bounds(for: .mediaBox).midX, accuracy: 2)
        XCTAssertFalse(first.contains("路上画的"))
        XCTAssertTrue(last.contains("封存后"))
        XCTAssertTrue(last.contains("路上画的"))
        XCTAssertTrue(last.contains("岸边的树"))
        let book = try XCTUnwrap(CGPDFDocument(url as CFURL))
        for page in 1...2 {
            let sheet = try XCTUnwrap(book.page(at: page))
            let dictionary = try XCTUnwrap(sheet.dictionary)
            var resources: CGPDFDictionaryRef?
            var images: CGPDFDictionaryRef?
            XCTAssertTrue(CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources))
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &images))
            XCTAssertGreaterThan(CGPDFDictionaryGetCount(try XCTUnwrap(images)), 0)
        }
    }

    func testCancellationBetweenPhotoRowsNeverOpensTheMissingNextPhoto() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = MediaVault(directory: root)
        let files = ["首张", "缺件", "末张"].map { MediaFile(name: $0 + ".png") }
        try vault.save(sampleImage(), as: files[0])
        let note = Passage(beganAt: start, blocks: [DiaryBlock(kind: .photo, assets: files)])
        let url = root.appending(path: "原文件.pdf")
        let original = Data("保留旧版".utf8)
        try original.write(to: url)
        let progress = Progress(totalUnitCount: 1)
        let watcher = progress.observe(\.fractionCompleted) { value, _ in
            if value.fractionCompleted > 0 { value.cancel() }
        }
        defer { watcher.invalidate() }
        XCTAssertThrowsError(try DiaryPDF.write(count: 1, media: vault, to: url, progress: progress) { _ in
            JournalEntry(day: Day(start), passages: [note])
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".partial") })
    }

    func testAudioOnPaperNeedsAValidLengthButDoesNotReadAudioFrames() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = MediaVault(directory: root, session: VaultSession(.init(size: .bits256)))
        let file = MediaFile(name: "雨声.m4a", duration: 127, waveform: [0.2, 0.7])
        let block = DiaryBlock(kind: .audio, assets: [file])
        let day = JournalEntry(day: Day(start), passages: [Passage(beganAt: start, blocks: [block])])
        let paper = root.appending(path: "日记.pdf")
        func export() throws { try DiaryPDF.write(count: 1, media: vault, to: paper) { _ in day } }
        try vault.save(Data(repeating: 52, count: 80), as: file)
        let url = vault.url(for: file)
        var content = try Data(contentsOf: url)
        content[content.count - 1] ^= 1
        try content.write(to: url)
        XCTAssertThrowsError(try vault.load(file))
        try export()
        let text = try XCTUnwrap(PDFDocument(url: paper)?.string)
        XCTAssertTrue(text.filter { !$0.isWhitespace }.contains("2:07"))
        try content.dropLast().write(to: url)
        XCTAssertThrowsError(try export())
        content[0] ^= 1
        try content.write(to: url)
        XCTAssertThrowsError(try export())
        try vault.save(Data(), as: file)
        XCTAssertThrowsError(try export())
        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try export())
        XCTAssertEqual(PDFDocument(url: paper)?.string, text)
    }

    func testMissingPhotoCannotReplacePreviousExport() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "原有文件.pdf")
        let previous = Data([13, 14, 15])
        try previous.write(to: url)
        let photo = DiaryBlock(kind: .photo, assets: [MediaFile(name: "空缺.png")])
        let entry = JournalEntry(day: Day(start), passages: [Passage(beganAt: start, blocks: [photo])])
        let media = MediaVault(directory: root)
        XCTAssertThrowsError(try DiaryPDF.write(count: 0, media: media, to: url) { _ in entry })
        XCTAssertThrowsError(try DiaryPDF.write(count: 1, media: media, to: url) { _ in entry })
        XCTAssertEqual(try Data(contentsOf: url), previous)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 1)
    }

    private func sampleImage() throws -> Data {
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(CGColor(red: 0.45, green: 0.6, blue: 0.9, alpha: 1))
        bitmap.fillEllipse(in: CGRect(x: 5, y: 5, width: 70, height: 50))
        let output = NSMutableData()
        let target = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(target, try XCTUnwrap(bitmap.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        return output as Data
    }
}
