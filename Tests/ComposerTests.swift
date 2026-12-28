import AVFAudio
import CryptoKit
import DiaryDomain
import ImageIO
import PencilKit
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import Diary

extension Sample {
    static func writeAAC(_ clip: MediaFile, to vault: MediaVault, bitRate: Int = 96_000,
                         samples: (AVAudioFile, Int) throws -> Void) throws {
        let temp = try TransferFile(name: clip.fileName)
        defer { temp.discard() }
        let rate = 44_100
        let writer = try AVAudioFile(forWriting: temp.file, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: bitRate
        ])
        try samples(writer, rate)
        writer.close()
        let plain = MediaVault(directory: temp.file.deletingLastPathComponent())
        try plain.withInput(temp.file) { size, read in
            try vault.writeOriginal(clip, size: size, read: read)
        }
    }
}

final class ComposerTests: XCTestCase {
    @MainActor func testSixInksKeepTheirStoredColourAcrossAppearances() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            for ink in InkTone.allCases {
                let body = NSMutableAttributedString(string: "晨光", attributes: JournalTypography().attributes)
                for color in [ink.color, ink.color.resolvedColor(with: traits)] {
                    body.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: body.length))
                    var block = DiaryBlock(text: body.string)
                    traits.performAsCurrent { block.styles = JournalTypography.styles(body) }
                    XCTAssertEqual(block.styles?.first?.tone ?? .ivory, ink)
                    XCTAssertEqual(block.styles == nil, ink == .ivory)
                    let stored = try JSONDecoder().decode(DiaryBlock.self, from: JSONEncoder().encode(block))
                    let reopened = JournalTypography.render(stored).attributes(at: 0, effectiveRange: nil)
                    let actual = try XCTUnwrap(reopened[.foregroundColor] as? UIColor).resolvedColor(with: traits)
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
                    XCTAssertTrue(actual.getRed(&r, green: &g, blue: &b, alpha: nil))
                    let expected = try XCTUnwrap(ink.color.resolvedColor(with: traits).cgColor.components)
                    for (a, e) in zip([r, g, b], expected) { XCTAssertEqual(a, e, accuracy: 0.006) }
                    XCTAssertEqual(JournalTypography(reopened).tone, ink)
                }
            }
        }
    }

    @MainActor func testBodyFacesKeepTextIndentAndEmphasisAcrossChanges() throws {
        let defaults = UserDefaults.standard
        let key = JournalFace.preference
        let prior = defaults.object(forKey: key)
        defer { defaults.set(prior, forKey: key) }
        defaults.removeObject(forKey: key)
        XCTAssertEqual(JournalFace.current, .kai)
        var block = DiaryBlock(text: "到家时雨停了，窗子还开着。")
        XCTAssertEqual((JournalTypography.render(block).attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.fontName,
                       "DiaryKai-Regular")
        for (option, name) in [(JournalFace.kai, "DiaryKai-Regular"), (.song, "DiarySong-Regular"),
                               (.light, "PingFangSC-Light"), (.original, JournalFace.original.font(InkParagraph.body.size).fontName)] {
            defaults.set(option.rawValue, forKey: key)
            let text = NSMutableAttributedString(attributedString: JournalTypography.render(block))
            let attrs = text.attributes(at: 0, effectiveRange: nil)
            XCTAssertEqual((attrs[.font] as? UIFont)?.fontName, name)
            XCTAssertEqual((attrs[.paragraphStyle] as? NSParagraphStyle)?.firstLineHeadIndent, 2 * InkParagraph.body.size)
            XCTAssertEqual(text.string, block.text)
            if !block.hasFormatting {
                _ = JournalTypography.format(.bold, in: text, selection: NSRange(location: 3, length: 2),
                                             style: JournalTypography())
            }
            XCTAssertTrue(JournalTypography(text.attributes(at: 3, effectiveRange: nil)).bold)
            block.styles = try XCTUnwrap(JournalTypography.styles(text))
        }
    }

    @MainActor func testBodyFollowsTheWholeEntryAndStaysFixedWhileWriting() throws {
        func size(_ text: String, editing: Bool = false, attachments: Int = 0, kind: DiaryBlock.Kind = .photo) -> CGFloat {
            let file = MediaFile(name: kind == .audio ? "a.m4a" : kind == .drawing ? "a.png" : "a.heic")
            let media = DiaryBlock(kind: kind, assets: Array(repeating: file, count: attachments))
            let page = [Passage(blocks: [DiaryBlock(text: text)]), Passage(blocks: [media])]
            return DiaryComposer.pageLayout(page, editing: editing).bodySize
        }
        XCTAssertEqual(size("下雪了。"), 24)
        XCTAssertEqual(size("", editing: true), 16.5)
        XCTAssertEqual(size(String(repeating: "雨", count: 120)), 18.5)
        XCTAssertEqual(size("", attachments: 1), 16.5)
        XCTAssertEqual(size("下雪了。", attachments: 1), 16.5)
        XCTAssertEqual(size("下雪了。", attachments: 1, kind: .drawing), 16.5)
        XCTAssertEqual(size("下雪了。", attachments: 1, kind: .audio), 18.5)
        XCTAssertEqual(size("雨", attachments: 2), 16.5)
        XCTAssertEqual(size(String(repeating: "雨", count: 800)), 16.5)
        let block = DiaryBlock(text: "回家 2026")
        var editor = InkEditor(block: block, passageID: UUID(), editing: false, requested: false,
                               cursor: InkCursor(), bodySize: size(block.text)) { _, _ in XCTFail("阅读不应写入") }
        let view = UITextView()
        let delegate = editor.makeCoordinator()
        for limit in [size(block.text), size(block.text, attachments: 1), size(block.text)] {
            editor.bodySize = limit
            delegate.update(editor, view: view)
            for index in [0, 3] {
                let attrs = view.textStorage.attributes(at: index, effectiveRange: nil)
                let displayed = limit * (UIDevice.current.userInterfaceIdiom == .pad ? 20 / 16.5 : 1)
                XCTAssertEqual(try XCTUnwrap(attrs[.font] as? UIFont).pointSize, displayed, accuracy: 0.01)
                XCTAssertEqual(try XCTUnwrap(attrs[.paragraphStyle] as? NSParagraphStyle).firstLineHeadIndent,
                               displayed * 2, accuracy: 0.01)
                XCTAssertEqual(JournalTypography(attrs).size, limit)
            }
        }
    }

    @MainActor func testDesktopRichTextKeepsItsAuthoredPointsOnPhone() throws {
        var title = JournalTypography()
        title.apply(.paragraph(.title), reference: title)
        title.size = 22
        let sample = NSMutableAttributedString(string: "归途\n", attributes: title.attributes)
        let body = String(repeating: "早班车沿河停了几次。", count: 40)
        sample.append(NSAttributedString(string: body, attributes: JournalTypography().attributes))
        let rtf = try sample.data(from: NSRange(location: 0, length: sample.length), documentAttributes: [
            .documentType: NSAttributedString.DocumentType.rtf, .textScaling: NSTextScalingType.standard.rawValue
        ])
        let block = DiaryBlock(text: sample.string, legacyRTF: rtf)
        let layout = DiaryComposer.pageLayout([Passage(blocks: [block])], editing: false)
        let read = JournalTypography.render(block, bodySize: layout.bodySize)
        for rich in [try XCTUnwrap(JournalTypography.legacyText(block)), read] {
            XCTAssertEqual((rich.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize, 22)
            XCTAssertEqual((rich.attribute(.font, at: 3, effectiveRange: nil) as? UIFont)?.pointSize, 16.5)
        }
    }

    @MainActor func testLegacyRTFConvertsOnlyOnEditAndCannotReplaceTheText() throws {
        let flush = NSMutableParagraphStyle()
        flush.alignment = .justified
        let old = NSAttributedString(string: "晨光", attributes: [
            .font: UIFont.boldSystemFont(ofSize: 15.5), .foregroundColor: InkTone.gold.storedColor,
            .underlineStyle: 1, .paragraphStyle: flush
        ])
        let bytes = try old.data(from: NSRange(location: 0, length: old.length),
                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let raw = #"{"kind":"text","text":"晨光","assets":[],"id":"\#(UUID())","rtf":"\#(bytes.base64EncodedString())"}"#
        let block = try JSONDecoder().decode(DiaryBlock.self, from: Data(raw.utf8))
        let encoded = try JSONEncoder().encode(block)
        XCTAssertEqual(try JSONDecoder().decode(DiaryBlock.self, from: encoded).legacyRTF, bytes)
        let read = JournalTypography.render(block, bodySize: 22)
        XCTAssertEqual(JournalTypography(read.attributes(at: 0, effectiveRange: nil)).size, 22)
        var saved: DiaryBlock?
        let editor = InkEditor(block: block, passageID: UUID(), editing: true, requested: false,
                               cursor: InkCursor()) { saved = $1 }
        let view = InkTextView()
        let coordinator = editor.makeCoordinator()
        coordinator.update(editor, view: view)
        coordinator.textViewDidBeginEditing(view)
        coordinator.textViewDidEndEditing(view)
        XCTAssertNil(saved)
        coordinator.textViewDidBeginEditing(view)
        view.insertText("。")
        coordinator.textViewDidChange(view)
        let changed = try XCTUnwrap(saved)
        XCTAssertNil(changed.legacyRTF)
        XCTAssertEqual(changed.id, block.id)
        XCTAssertEqual(changed.text, "晨光。")
        let run = try XCTUnwrap(changed.styles?.first)
        XCTAssertEqual(run.tone, .gold)
        XCTAssertEqual(run.underline, true)
        XCTAssertEqual(run.bold, true)
        XCTAssertEqual(run.flush, true)
        XCTAssertNil(run.size)
        var mismatch = block
        mismatch.text = "原文"
        XCTAssertNil(JournalTypography.legacyText(mismatch))
        XCTAssertEqual(JournalTypography.render(mismatch).string, "原文")
        var large = block
        large.legacyRTF?.append(Data(repeating: 32, count: 4 * 1024 * 1024))
        XCTAssertNil(JournalTypography.legacyText(large))
        XCTAssertEqual(JournalTypography.render(large).string, block.text)
        XCTAssertNotNil(large.legacyRTF)
    }

    @MainActor func testSparseStylesPreserveUnicodeAndResizedHeadingRoles() throws {
        let prefix = "🌙e\u{301}👩🏽‍🎨"
        var heading = JournalTypography()
        heading.apply(.paragraph(.title), reference: heading)
        heading.size = 20
        let rich = NSMutableAttributedString(string: "月\n", attributes: heading.attributes)
        heading.apply(.paragraph(.subhead), reference: heading)
        heading.size = 23.5
        rich.append(NSAttributedString(string: "小\n", attributes: heading.attributes))
        rich.append(NSAttributedString(string: prefix, attributes: JournalTypography().attributes))
        var accent = JournalTypography()
        accent.tone = .celadon
        accent.italic = true
        rich.append(NSAttributedString(string: "风雨", attributes: accent.attributes))
        rich.addAttribute(.kern, value: 0.1, range: NSRange(location: rich.length - 1, length: 1))
        let block = DiaryBlock(text: rich.string, styles: JournalTypography.styles(rich))
        let data = try JSONEncoder().encode(block)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("\"rtf\""))
        let copy = try JSONDecoder().decode(DiaryBlock.self, from: data)
        XCTAssertEqual(copy.styles, [TextRun(start: 0, length: 2, paragraph: .title, size: 20),
                                     TextRun(start: 2, length: 2, paragraph: .subhead, size: 23.5),
                                     TextRun(start: 4 + prefix.utf16.count, length: 2, tone: .celadon, italic: true)])
        let restored = JournalTypography.render(copy)
        XCTAssertEqual(JournalTypography.styles(restored), copy.styles)
        XCTAssertTrue(restored.string.utf8.elementsEqual(rich.string.utf8))
        XCTAssertNil(JournalTypography.styles(JournalTypography.render(DiaryBlock(text: prefix))))
        XCTAssertEqual(JournalTypography.readingLimit(copy), 19)
    }

    @MainActor func testInvalidStyleRangesCannotReachTextKitOrPassArchiveChecks() throws {
        let first = TextRun(start: 0, length: 2, bold: true)
        for runs in [[TextRun(start: 0, length: 1)], [TextRun(start: 1, length: 2)],
                     [first, first], [TextRun(start: .max, length: 1)], [TextRun(start: 2, length: .max)],
                     [TextRun(start: -1, length: 1)], [TextRun(start: 2, length: 0)],
                     [TextRun(start: 0, length: 2, size: 99)]] {
            let block = DiaryBlock(text: "🌙月", styles: runs)
            XCTAssertNil(block.validStyles)
            let read = JournalTypography.render(block)
            XCTAssertEqual(read.string, block.text)
            XCTAssertNil(JournalTypography.styles(read))
            let page = Passage(beganAt: Sample.midday, blocks: [block])
            XCTAssertThrowsError(try JournalEntry(day: Day(Sample.midday), passages: [page]).validate())
        }
    }

    @MainActor func testReadingBlankLinesAndPhotoPositionSurviveSwitchingToEditAndBack() throws {
        let text = String(repeating: "过了桥，才想起那家小店。\n\n", count: 12) + "还是照旧开着。"
        let block = DiaryBlock(text: text)
        let image = DiaryBlock(kind: .photo, assets: [MediaFile(name: "桥.jpg", width: 900, height: 600)])
        let part = Passage(blocks: [block, image])
        let cursor = InkCursor(), view = UITextView()
        func editor(_ editing: Bool) -> InkEditor {
            InkEditor(block: block, passageID: part.id, editing: editing, requested: false, cursor: cursor) {
                _, _ in XCTFail("切换阅读模式不应改写日记")
            }
        }
        let coordinator = editor(false).makeCoordinator()
        let cache = DiaryComposer.TextHeights()
        var positions: [CGFloat] = []
        for editing in [false, true, false] {
            coordinator.update(editor(editing), view: view)
            XCTAssertEqual(view.text, text)
            let blank = (text as NSString).range(of: "\n\n").location + 1
            let style = try XCTUnwrap(view.textStorage.attribute(.paragraphStyle, at: blank, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertEqual(style.maximumLineHeight > 0, SkyPlatform.largeScreen && !editing)
            func top(_ heights: DiaryComposer.TextHeights?) throws -> CGFloat {
                let rows = DiaryComposer.mediaTargets(in: [part], width: 880, viewportHeight: 758, scale: 2,
                                                      editing: editing, yRange: 0...10000, heights: heights)
                return try XCTUnwrap(rows.first?.minY)
            }
            positions.append(try top(cache))
            XCTAssertEqual(positions.last, try top(nil))
        }
        XCTAssertEqual(positions.first, positions.last)
        if SkyPlatform.largeScreen { XCTAssertLessThan(positions[0], positions[1]) }
    }

    @MainActor func testReadingSizeKeepsStoredEmphasisHeadingsAndManualSizes() throws {
        var body = JournalTypography()
        body.bold = true
        let rich = NSMutableAttributedString(string: "雨", attributes: body.attributes)
        body.size = 17 // One increment above the former default.
        rich.append(NSAttributedString(string: "风", attributes: body.attributes))
        body.apply(.paragraph(.title), reference: body)
        rich.append(NSAttributedString(string: "\n夜", attributes: body.attributes))
        let runs = try XCTUnwrap(JournalTypography.styles(rich))
        XCTAssertNil(runs.first?.size)
        let block = DiaryBlock(text: rich.string, styles: runs)
        XCTAssertEqual(DiaryComposer.pageLayout([Passage(blocks: [block])], editing: false).bodySize, 16.5)
        for size: CGFloat in [17.5, 16.5] {
            let read = JournalTypography.render(block, bodySize: size)
            let normal = JournalTypography(read.attributes(at: 0, effectiveRange: nil))
            XCTAssertEqual(normal.size, size)
            XCTAssertTrue(normal.bold)
            XCTAssertEqual(JournalTypography(read.attributes(at: 1, effectiveRange: nil)).size, 17)
            XCTAssertEqual(JournalTypography(read.attributes(at: 3, effectiveRange: nil)).size, 23)
        }
    }

    @MainActor func testLiningFiguresWhenTypingAndReopeningMixedText() throws {
        let original = try XCTUnwrap(JournalTypography().writingAttributes()[.font] as? UIFont)
        let editor = InkEditor(block: DiaryBlock(), passageID: UUID(), editing: true,
                               requested: false, cursor: InkCursor()) { _, _ in }
        let coordinator = editor.makeCoordinator()
        let view = UITextView()
        coordinator.update(editor, view: view)
        view.insertText("雨☂️ A")
        view.insertText("0123456789")
        view.insertText("B。")
        let text = "雨☂️ A0123456789B。"
        let digits = (text as NSString).range(of: "0123456789")
        func check(_ storage: NSTextStorage, bold: Bool) throws {
            XCTAssertEqual(storage.string, text)
            func font(_ offset: Int) throws -> UIFont {
                try XCTUnwrap(storage.attribute(.font, at: offset, effectiveRange: nil) as? UIFont)
            }
            XCTAssertEqual(try font(digits.location - 1), original)
            XCTAssertEqual(try font(NSMaxRange(digits)), original)
            for index in digits.location..<NSMaxRange(digits) {
                let face = try font(index)
                XCTAssertEqual(face.familyName, "Palatino")
                XCTAssertEqual(face.pointSize, original.pointSize, accuracy: 0.1)
                XCTAssertEqual(face.fontDescriptor.symbolicTraits.contains(.traitBold), bold)
            }
        }
        try check(view.textStorage, bold: false)
        _ = JournalTypography.format(.bold, in: view.textStorage, selection: digits, style: JournalTypography())
        try check(view.textStorage, bold: true)
        let block = DiaryBlock(text: text, styles: try XCTUnwrap(JournalTypography.styles(view.textStorage)))
        let reader = InkEditor(block: block, passageID: editor.passageID, editing: false,
                               requested: false, cursor: InkCursor()) { _, _ in }
        let reopened = UITextView()
        let delegate = reader.makeCoordinator()
        delegate.update(reader, view: reopened)
        try check(reopened.textStorage, bold: true)
    }

    @MainActor func testClearingStylesThenUndoAndPastingUntaggedText() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = PresentationProbe()
        let ready = expectation(description: "editor is onscreen")
        root.appeared = ready
        window.rootViewController = root
        let previous = scene.keyWindow
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        await fulfillment(of: [ready], timeout: 2)
        let view = InkTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        window.rootViewController?.view.addSubview(view)
        let runs = [TextRun(start: 1, length: 2, tone: .celadon, italic: true)]
        var saved = DiaryBlock(text: "风13雨", styles: runs)
        let editor = InkEditor(block: saved, passageID: UUID(), editing: true,
                               requested: false, cursor: InkCursor()) { saved = $1 }
        let coordinator = editor.makeCoordinator()
        view.delegate = coordinator
        coordinator.update(editor, view: view)
        XCTAssertTrue(view.becomeFirstResponder())
        let undo = try XCTUnwrap(view.undoManager)
        view.selectedRange = NSRange(location: 1, length: 2)
        view.deleteBackward()
        XCTAssertEqual(saved.text, "风雨")
        XCTAssertNil(saved.styles)
        XCTAssertFalse(JournalTypography.needsStyles(in: view.textStorage, range: NSRange(location: 0, length: 2)))
        undo.undo()
        XCTAssertEqual(saved.text, "风13雨")
        XCTAssertEqual(saved.styles, runs)
        undo.redo()
        XCTAssertEqual(saved.text, "风雨")
        XCTAssertNil(saved.styles)
        let pasted = NSAttributedString(string: "🌙\n晨光", attributes: [
            .font: UIFont.boldSystemFont(ofSize: 18), .foregroundColor: InkTone.mist.storedColor
        ])
        view.textStorage.insert(pasted, at: 1)
        coordinator.textViewDidChange(view)
        XCTAssertEqual(saved.text, "风🌙\n晨光雨")
        XCTAssertEqual(saved.styles, [TextRun(start: 1, length: pasted.length, size: 18, tone: .mist, bold: true)])
    }

    @MainActor func testEmptyStyledParagraphSurvivesCompositionAndCanReturnToPlainText() throws {
        var saved = DiaryBlock()
        let cursor = InkCursor()
        let editor = InkEditor(block: saved, passageID: UUID(), editing: true,
                               requested: false, cursor: cursor) { saved = $1 }
        let coordinator = editor.makeCoordinator()
        let view = InkTextView()
        coordinator.update(editor, view: view)
        coordinator.textViewDidBeginEditing(view)
        coordinator.apply(.tone(.celadon))
        view.setMarkedText("jin", selectedRange: NSRange(location: 3, length: 0))
        coordinator.textViewDidChange(view)
        XCTAssertTrue(saved.text.isEmpty)
        view.setMarkedText("今", selectedRange: NSRange(location: 1, length: 0))
        view.unmarkText()
        view.insertText("天23度")
        coordinator.textViewDidChange(view)
        XCTAssertEqual(saved.text, "今天23度")
        XCTAssertEqual(saved.styles, [TextRun(start: 0, length: 5, tone: .celadon)])
        coordinator.apply(.tone(.ivory))
        XCTAssertNil(saved.styles)
        view.insertText("风")
        coordinator.textViewDidChange(view)
        XCTAssertNil(saved.styles)
    }

    @MainActor func testParagraphShapeAndFormattingSurviveSaveAndMediaSplit() async throws {
        var passage = Passage()
        var text = passage.blocks[0]
        text.text = "晨起☕️\n读书，听雨。"
        let rich = NSMutableAttributedString(attributedString: JournalTypography.render(text))
        let style = try XCTUnwrap(rich.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(style.firstLineHeadIndent, InkParagraph.body.size * 2)
        XCTAssertEqual(rich.string, text.text)

        let selection = (text.text as NSString).range(of: "听雨")
        var format = JournalTypography()
        for action in [InkAction.bold, .italic, .strike, .underline, .tone(.gold), .scale(1.5)] {
            format = JournalTypography.format(action, in: rich, selection: selection, style: format)
        }
        _ = JournalTypography.format(.paragraph(.title), in: rich, selection: NSRange(location: 1, length: 0),
                                    style: JournalTypography())
        text.styles = try XCTUnwrap(JournalTypography.styles(rich))
        let time = Date(timeIntervalSince1970: 1000)
        passage.replaceText(text, at: time)
        let point = InsertionPoint(passageID: passage.id, blockID: text.id, offset: selection.location)
        let photo = DiaryBlock(kind: .photo, assets: [MediaFile(name: "原片.heic")])
        _ = passage.insert(photo, at: point, began: time.addingTimeInterval(40))
        XCTAssertEqual(passage.blocks.map(\.kind), [.text, .photo, .text])
        XCTAssertEqual(passage.blocks.map(\.text).joined(), text.text)
        XCTAssertEqual(passage.beganAt, time)
        let left = JournalTypography.render(passage.blocks[0])
        let right = JournalTypography.render(passage.blocks[2])
        XCTAssertEqual(JournalTypography(left.attributes(at: 0, effectiveRange: nil)).paragraph, .title)
        XCTAssertEqual(JournalTypography(right.attributes(at: 0, effectiveRange: nil)), format)
        XCTAssertEqual(JournalTypography(right.attributes(at: 2, effectiveRange: nil)), JournalTypography())
        _ = passage.changeAttachment(photo.id, .remove(photo.assets[0].id))
        XCTAssertEqual(passage.blocks.count, 1)
        XCTAssertEqual(passage.plainText, text.text)
        let rejoined = JournalTypography.render(passage.blocks[0])
        XCTAssertEqual(JournalTypography(rejoined.attributes(at: selection.location, effectiveRange: nil)), format)
    }

    @MainActor func testEmptyCancellationAndFirstActualTime() async {
        for kind in [DiaryBlock.Kind.photo, .audio, .drawing] {
            var passage = Passage()
            var empty = passage.blocks[0]
            let time = Date(timeIntervalSince1970: 500)
            let point = InsertionPoint(passageID: passage.id, blockID: empty.id, offset: 0)
            empty.text = "  \n"
            passage.replaceText(empty, at: .distantPast)
            XCTAssertNil(passage.insert(DiaryBlock(kind: kind), at: point, began: .distantPast))
            XCTAssertNil(passage.beganAt)
            XCTAssertTrue(passage.isEmpty)
            let media = DiaryBlock(kind: kind, assets: [MediaFile(name: "测试.dat")])
            XCTAssertNotNil(passage.insert(media, at: point, began: time))
            XCTAssertEqual(passage.beganAt, time)
            XCTAssertFalse(passage.isEmpty)
            var tail = passage.blocks[1]
            tail.text = "之后才输入文字"
            passage.replaceText(tail, at: .now)
            XCTAssertEqual(passage.beganAt, time)
        }
    }

    @MainActor func testPhotoOrderingAndInsertionBetweenGroups() async throws {
        var passage = Passage()
        let a = MediaFile(name: "a.png"), b = MediaFile(name: "b.png"), c = MediaFile(name: "c.png")
        for files in [[a, b], [c]] {
            let point = InsertionPoint(passageID: passage.id, blockID: try XCTUnwrap(passage.blocks.last?.id), offset: 0)
            XCTAssertNotNil(passage.insert(DiaryBlock(kind: .photo, assets: files), at: point, began: .now))
        }
        XCTAssertEqual(passage.blocks.count, 2)
        XCTAssertEqual(passage.blocks[0].assets, [a, b, c])
        let group = passage.blocks[0].id
        _ = passage.changeAttachment(group, .movePhoto(b.id, 1))
        _ = passage.changeAttachment(group, .separatePhotos)
        XCTAssertEqual(passage.blocks.map(\.assets), [[a], [c], [b], []])
        _ = passage.changeAttachment(passage.blocks[1].id, .joinPrevious)
        _ = passage.changeAttachment(passage.blocks[0].id, .move(1))
        let inserted = passage.changeAttachment(passage.blocks[0].id, .insertText(after: true))
        XCTAssertEqual(inserted, passage.blocks[1].id)
        XCTAssertEqual(passage.blocks[1].kind, .text)
        XCTAssertEqual(passage.media, [b, a, c])
        _ = passage.changeAttachment(passage.blocks[2].id, .remove(c.id))
        XCTAssertEqual(passage.media, [b, a])
    }

    @MainActor func testPhotoImportKeepsEachSuccessInTheDraftAndPreservesCaret() async throws {
        let original = DiaryBlock(text: "灯下听雨")
        let first = Date(timeIntervalSince1970: 300)
        var note = Passage(beganAt: first, blocks: [original])
        let point = InsertionPoint(passageID: note.id, blockID: original.id, offset: 2)
        var batch = PhotoImport(anchor: point, began: first.addingTimeInterval(20))
        let a = MediaFile(name: "a.jpg"), b = MediaFile(name: "b.jpg")
        batch.append(a, to: &note)
        let caret = try XCTUnwrap(batch.tailID)
        // The snapshot available to autosave while the next item is still downloading.
        let draft = try JSONDecoder().decode(Passage.self, from: JSONEncoder().encode(note))
        XCTAssertEqual(draft.media, [a])
        XCTAssertEqual(draft.blocks.map(\.text), ["灯下", "", "听雨"])
        batch.append(nil, to: &note)
        XCTAssertEqual(note, draft)
        batch.append(b, to: &note)
        XCTAssertTrue(batch.failed)
        XCTAssertEqual(batch.completed, 3)
        XCTAssertEqual(note.blocks.map(\.assets), [[], [a, b], []])
        XCTAssertEqual(note.blocks.last?.id, caret)
        XCTAssertEqual(batch.tailID, caret)
        XCTAssertEqual(note.beganAt, first)

        var blank = Passage()
        let start = InsertionPoint(passageID: blank.id, blockID: blank.blocks[0].id, offset: 0)
        var photos = PhotoImport(anchor: start, began: first)
        photos.append(nil, to: &blank)
        XCTAssertNil(blank.beganAt)
        photos.append(a, to: &blank)
        let next = InsertionPoint(passageID: blank.id, blockID: try XCTUnwrap(photos.tailID), offset: 0)
        var more = PhotoImport(anchor: next, began: first.addingTimeInterval(30))
        more.append(b, to: &blank)
        XCTAssertEqual(blank.blocks.map(\.assets), [[a, b], []])
        XCTAssertEqual(blank.beganAt, first)
    }

    @MainActor func testPhotoImportRejectsCompletedWritesAfterCancellationOrRelock() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256)
        let session = VaultSession(key)
        let store = try JournalStore(folder: root, access: session)
        let book = Notebook(store: store, locate: false)
        try await book.start()
        let ticket = try XCTUnwrap(book.session)
        let grant = try XCTUnwrap(DiaryComposer.ImportGrant(book))
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { _ in }
        let kept = try await DiaryImages.store(bytes, in: store.media)
        XCTAssertTrue(grant.accept(kept, in: book, slotAvailable: true))
        book.replace([Passage(beganAt: .now, blocks: [DiaryBlock(kind: .photo, assets: [kept])])])
        await book.flush()

        // Only delivery on the main actor is outstanding. Both copies are already on disk.
        let cancelled = try await DiaryImages.store(bytes, in: store.media)
        let stale = try await DiaryImages.store(bytes, in: store.media)
        let delivery = Task { grant.accept(cancelled, in: book, slotAvailable: true) }
        delivery.cancel()
        let accepted = await delivery.value
        XCTAssertFalse(accepted)
        XCTAssertTrue(try store.media.isMissing(cancelled.fileName))

        session.lock()
        XCTAssertFalse(grant.accept(kept, in: book, slotAvailable: true))
        session.activate(key)
        XCTAssertFalse(grant.accept(stale, in: book, slotAvailable: true))
        XCTAssertTrue(try store.media.isMissing(stale.fileName))
        XCTAssertEqual(try store.media.load(kept), bytes)
        let draft = try await store.entry(ticket.day)
        XCTAssertEqual(draft?.media, [kept])
    }

    @MainActor func testRegroupAfterMovingAnotherPassageRepairsDeadCaret() throws {
        let a = DiaryBlock(kind: .photo, assets: [MediaFile(name: "a.jpg")])
        let b = DiaryBlock(kind: .photo, assets: [MediaFile(name: "b.jpg")])
        let gap = DiaryBlock(), tail = DiaryBlock(text: "后记")
        let note = Passage(blocks: [a, gap, b])
        let cursor = InkCursor()
        cursor.focus(passage: note.id, block: gap.id)
        let stale = try XCTUnwrap(cursor.insertion(in: [note]))
        let trailing = Passage()
        var merged = note.groupingPhotos
        let repaired = try XCTUnwrap(cursor.insertion(in: [merged, trailing]))
        XCTAssertEqual(repaired.passageID, trailing.id)
        XCTAssertEqual(repaired.blockID, trailing.blocks[0].id)
        var invalid = PhotoImport(anchor: stale, began: .now)
        XCTAssertFalse(invalid.append(MediaFile(name: "lost.png"), to: &merged))
        XCTAssertTrue(invalid.failed)
        XCTAssertEqual(merged.media, a.assets + b.assets)
        merged.blocks.append(tail)
        let local = try XCTUnwrap(cursor.insertion(in: [merged, trailing]))
        XCTAssertEqual(local.passageID, note.id)
        XCTAssertEqual(local.blockID, tail.id)
        for kind in [DiaryBlock.Kind.audio, .drawing, .photo] {
            var part = merged
            let file = MediaFile(name: kind == .audio ? "1.m4a" : "1.png")
            let item = DiaryBlock(kind: kind, assets: [file])
            XCTAssertNotNil(part.insert(item, at: local, began: .now))
            XCTAssertEqual(part.media.last, file)
            XCTAssertEqual(part.plainText, "后记")
        }
    }

    @MainActor func testRegroupAcrossEmptyTextDoesNotLoseTheInsertionPoint() async throws {
        let a = DiaryBlock(kind: .photo, assets: [MediaFile(name: "a.jpg")])
        let b = DiaryBlock(kind: .photo, assets: [MediaFile(name: "b.jpg")])
        let tail = DiaryBlock(text: "还有一段")
        var note = Passage(blocks: [a, b, tail])
        let emptyID = try XCTUnwrap(note.changeAttachment(a.id, .insertText(after: true)))
        XCTAssertEqual(note.neighbor(of: 0, direction: 1), 2)
        XCTAssertEqual(note.neighbor(of: 2, direction: -1), 0)
        _ = note.changeAttachment(b.id, .move(-1))
        XCTAssertEqual(note.media, b.assets + a.assets)
        let focus = note.changeAttachment(a.id, .joinPrevious, focused: emptyID)
        XCTAssertEqual(focus, tail.id)
        XCTAssertEqual(note.blocks.count, 2)
        XCTAssertEqual(note.blocks.last, tail)
        XCTAssertEqual(note.blocks.first?.assets, b.assets + a.assets)
        var separate = Passage(blocks: [a, tail, b])
        _ = separate.changeAttachment(b.id, .joinPrevious)
        XCTAssertEqual(separate.blocks, [a, tail, b])
        XCTAssertEqual(separate.groupingPhotos, separate)
        separate.replaceText(DiaryBlock(id: tail.id), at: .now)
        let folder = Sample.root()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try JournalStore(folder: folder)
        let saved = try await Sample.write(store, [separate])
        XCTAssertEqual(separate.blocks[1].id, tail.id)
        var group = try XCTUnwrap(saved.passages.first)
        XCTAssertEqual(group.blocks.map(\.assets), [a.assets + b.assets])
        _ = group.changeAttachment(a.id, .separatePhotos)
        let reopened = try await Sample.write(store, [group])
        XCTAssertEqual(reopened.passages.first?.groupingPhotos.blocks.map(\.assets), [a.assets, b.assets])

        let audio = DiaryBlock(kind: .audio, assets: [MediaFile(name: "湖面.m4a")])
        var mixed = Passage(blocks: [a, audio, b])
        XCTAssertEqual(mixed.groupingPhotos, mixed)
        _ = mixed.changeAttachment(audio.id, .remove(audio.assets[0].id))
        XCTAssertEqual(mixed.blocks.map(\.assets), [a.assets + b.assets])
        var moving = Passage(blocks: [a, tail, b])
        _ = moving.changeAttachment(b.id, .move(-1))
        XCTAssertEqual(moving.blocks.map(\.assets), [a.assets + b.assets, []])
        XCTAssertEqual(moving.blocks.last, tail)
    }

    @MainActor func testCaptionsFollowThePhotoBlockAcrossGroupingAndMoves() throws {
        let a = DiaryBlock(kind: .photo, text: "渡口", assets: [MediaFile(name: "船.jpg")])
        let b = DiaryBlock(kind: .photo, text: "远山", assets: [MediaFile(name: "山.jpg"), MediaFile(name: "云.jpg")])
        let tail = DiaryBlock()
        var note = Passage(blocks: [a, tail, b])
        XCTAssertEqual(note.groupingPhotos, note)
        let point = InsertionPoint(passageID: note.id, blockID: tail.id, offset: 0)
        let c = DiaryBlock(kind: .photo, assets: [MediaFile(name: "水.jpg")])
        XCTAssertNotNil(note.insert(c, at: point, began: .now))
        XCTAssertEqual(note.blocks.filter { $0.kind == .photo }.map(\.assets), [a.assets, c.assets, b.assets])
        XCTAssertEqual(note.groupingPhotos.blocks, note.blocks)
        var cleared = note
        var first = a
        first.text = ""
        cleared.replaceText(first, at: .now)
        XCTAssertEqual(cleared.groupingPhotos.blocks.first?.assets, a.assets + c.assets)
        XCTAssertEqual(cleared.groupingPhotos.blocks.last, b)
        _ = note.changeAttachment(c.id, .remove(c.assets[0].id))
        _ = note.changeAttachment(b.id, .move(-1))
        XCTAssertEqual(note.blocks.first, b)
        _ = note.changeAttachment(a.id, .joinPrevious)
        XCTAssertEqual(note.blocks.first?.caption, "远山\n渡口")
        _ = note.changeAttachment(b.id, .movePhoto(a.assets[0].id, -1))
        XCTAssertEqual(note.blocks.first?.caption, "远山\n渡口")
        _ = note.changeAttachment(b.id, .separatePhotos)
        XCTAssertEqual(note.blocks.map(\.caption), ["", "", "远山\n渡口"])
        var edit = b
        edit.text = "桥下"
        note.replaceText(edit, at: .now)
        XCTAssertEqual(note.blocks.last?.assets, [b.assets[1]])
        XCTAssertEqual(note.plainText, "桥下")
        _ = note.changeAttachment(b.id, .remove(b.assets[1].id))
        XCTAssertTrue(note.plainText.isEmpty)
    }

    @MainActor func testOriginalBytesAndThumbnail() async throws {
        let vault = MediaVault(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let drawing = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 40)).pngData { canvas in
            UIColor.orange.setFill()
            canvas.fill(CGRect(x: 10, y: 10, width: 20, height: 20))
        }
        let file = try await DiaryImages.store(drawing, in: vault, drawing: true)
        XCTAssertEqual(DiaryImages.ratio(file), 2)
        XCTAssertEqual(try vault.load(file), drawing)
        let thumbnail = try await DiaryImages.load(file, in: vault, pixels: 48)
        XCTAssertEqual(thumbnail.width, 48)
        XCTAssertEqual(thumbnail.height, 24)
        let list = [file, MediaFile(name: "b.png", width: 50, height: 90),
                    MediaFile(name: "c.png", width: 200, height: 30)]
        let landscape = MediaFile(name: "d.jpg", width: 3, height: 2)
        let vertical = MediaFile(name: "e.jpg", width: 9, height: 16)
        for files in [list, [file, landscape, vertical], Array(repeating: vertical, count: 7)] {
            let rows = DiaryImages.rows(files, width: 315)
            XCTAssertEqual(rows.flatMap(\.photos), files)
            for row in rows {
                let span = row.photos.reduce(CGFloat.zero) { $0 + DiaryImages.ratio($1) * row.height }
                XCTAssertEqual(span + CGFloat(row.photos.count - 1) * DiaryImages.gap, 315, accuracy: 0.01)
                XCTAssertLessThanOrEqual(row.height, 315 * 1.55 + 0.01)
            }
        }
    }

    @MainActor func testCancelledMediaWorkKeepsTheOriginalAndCanResume() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = MediaVault(directory: folder)
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 60)).pngData { canvas in
            UIColor.white.setFill()
            canvas.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        let original = try await DiaryImages.store(bytes, in: vault)
        // Both tasks inherit the main actor, so cancellation precedes their first suspension.
        let read = Task { try await DiaryImages.load(original, in: vault, pixels: 100) }
        let write = Task { try await DiaryImages.store(bytes, in: vault) }
        read.cancel()
        write.cancel()
        do {
            _ = try await read.value
            XCTFail("已取消的预览仍返回了位图")
        } catch is CancellationError {}
        do {
            _ = try await write.value
            XCTFail("已取消的导入仍写入了文件")
        } catch is CancellationError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [original.fileName])
        XCTAssertEqual(try vault.load(original), bytes)
        let resumed = try await DiaryImages.load(original, in: vault, pixels: 60)
        XCTAssertEqual(resumed.width, 60)
        XCTAssertEqual(resumed.height, 30)
    }

    func testWaveformPreservesPeaksAndBoundsMemory() {
        var envelope = LevelEnvelope()
        for n in 0...72_000 { envelope.add(decibels: n == 1 ? 0 : -80) }
        XCTAssertLessThan(envelope.peaks.count, 192)
        XCTAssertEqual(envelope.peaks.max(), 1)
        XCTAssertEqual(envelope.peaks.min(), 0)
    }

    @MainActor func testInactiveEditorKeepsItsParagraphUntilTheKeyboardReturns() {
        let cursor = InkCursor(), lookahead = ScrollLookahead()
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 540, height: 340))
        scroll.contentSize = CGSize(width: 540, height: 1800)
        lookahead.scrollView = scroll
        let ink = InkTextView(frame: CGRect(x: 0, y: 520, width: 540, height: 220))
        ink.isScrollEnabled = false
        ink.text = "雨停了，窗外有一小片蓝天。"
        let selection = NSRange(location: 4, length: 2)
        ink.selectedRange = selection
        scroll.addSubview(ink)
        scroll.contentOffset.y = 500
        ink.layoutIfNeeded()
        lookahead.rememberPosition(cursor)

        // Earlier paragraphs gained 200 points of height in split view.
        scroll.frame.size.width = 390
        ink.frame.origin.y += 200
        cursor.focus(passage: UUID(), block: UUID())
        lookahead.restorePosition(cursor)
        XCTAssertEqual(scroll.contentOffset.y, 500, accuracy: 1)
        cursor.dismiss()
        lookahead.restorePosition(cursor)
        XCTAssertEqual(scroll.contentOffset.y, 700, accuracy: 1)
        XCTAssertEqual(ink.selectedRange, selection)

        cursor.keyboardOpen = true
        lookahead.rememberPosition(cursor)
        scroll.contentOffset.y = 820
        cursor.keyboardOpen = false
        lookahead.restorePosition(cursor)
        XCTAssertEqual(scroll.contentOffset.y, 820, accuracy: 1)
    }

    #if targetEnvironment(simulator)
    @MainActor func testBackgroundSketchPreservesInkAndTransparentMargin() async throws {
        let points: [PKStrokePoint] = (0..<6).map { i in
            let position = CGPoint(x: CGFloat(22 + i * 8), y: CGFloat(35 + i * 5))
            return PKStrokePoint(location: position, timeOffset: 0.02 * Double(i),
                                 size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Sample.midday)
        let drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: InkTone.mist.storedColor), path: path)])
        let traits = UITraitCollection(userInterfaceStyle: .light)
        for height in [160, 960] {
            let bounds = CGRect(x: 0, y: 0, width: 124, height: height)
            let canvas = DrawingCanvas(frame: bounds)
            canvas.drawing = drawing
            XCTAssertEqual(canvas.exportBounds, bounds)
            canvas.rememberPaper()
            canvas.frame.size = CGSize(width: 42, height: 44)
            canvas.layoutIfNeeded()
            canvas.contentOffset = CGPoint(x: 10, y: 12)
            XCTAssertEqual(canvas.contentSize, bounds.size)
            XCTAssertEqual(canvas.exportBounds, bounds)
            let scale = min(3, 2400 / bounds.height)
            var reference: UIImage?
            traits.performAsCurrent { reference = drawing.image(from: bounds, scale: scale) }
            let bytes = try await SketchSheet.png(canvas.drawing, bounds: canvas.exportBounds, traits: traits)
            let saved = try XCTUnwrap(UIImage(data: bytes)?.cgImage)
            let previous = try XCTUnwrap(reference?.cgImage)
            XCTAssertEqual(saved.width, previous.width)
            XCTAssertEqual(saved.height, min(3 * height, 2400))
            func pixels(_ image: CGImage) throws -> Data {
                let ctx = try XCTUnwrap(CGContext(data: nil, width: saved.width, height: saved.height,
                    bitsPerComponent: 8, bytesPerRow: 4 * saved.width, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: saved.width, height: saved.height))
                return Data(bytes: try XCTUnwrap(ctx.data), count: ctx.bytesPerRow * saved.height)
            }
            let result = try pixels(saved)
            XCTAssertTrue(result.contains { $0 > 0 })
            XCTAssertEqual(result[3], 0)
            XCTAssertEqual(result, try pixels(previous))
        }
        // A stroke finishing across a resize can extend past the recorded page.
        let canvas = DrawingCanvas(frame: CGRect(x: 0, y: 0, width: 40, height: 32))
        canvas.rememberPaper()
        canvas.drawing = drawing
        XCTAssertTrue(canvas.exportBounds.contains(drawing.bounds))
    }

    // The signal is only decoded offline. Playback uses a separate all-zero recording.
    private func aacFixture(in vault: MediaVault, silent: Bool) throws -> MediaFile {
        var clip = MediaFile(name: "合成.m4a")
        try Sample.writeAAC(clip, to: vault) { writer, rate in
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: AVAudioFrameCount(rate)))
            pcm.frameLength = pcm.frameCapacity
            let samples = try XCTUnwrap(pcm.floatChannelData?[0])
            for second in 0..<4 {
                for i in 0..<rate {
                    samples[i] = silent || second == 0 ? 0 : 0.5 * sin(2 * .pi * 440 * Float(i) / Float(rate))
                }
                try writer.write(from: pcm)
            }
        }

        let reader = try AVAudioFile(forReading: vault.url(for: clip))
        XCTAssertEqual(reader.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatMPEG4AAC)
        let frames = AVAudioFrameCount(reader.processingFormat.sampleRate / 10)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: frames))
        var envelope = LevelEnvelope()
        while reader.framePosition < reader.length {
            try reader.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            let decoded = try XCTUnwrap(buffer.floatChannelData?[0])
            var peak: Float = 0
            for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(decoded[i])) }
            envelope.add(decibels: 20 * log10(max(peak, 0.00001)))
            clip.duration += Double(buffer.frameLength) / reader.processingFormat.sampleRate
        }
        reader.close()
        clip.waveform = envelope.peaks
        return clip
    }

    func testLocalAACIntegrityPersistsAcrossRelaunchAndProtectsBackupAndOriginalExport() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let recording = try aacFixture(in: store.media, silent: true)
        var note = Sample.note("录音旁的字")
        note.blocks.append(DiaryBlock(kind: .audio, assets: [recording]))
        let day = try await Sample.write(store, [note]).day
        let url = store.media.url(for: recording)
        let bytes = try Data(contentsOf: url)
        let archive = try await store.backup(password: "录音")
        defer { archive.discard() }
        let reopened = try JournalStore(folder: root)
        var replaced = bytes
        replaced[replaced.count - 1] ^= 1
        for broken in [Data(bytes.prefix(128)), replaced] {
            try broken.write(to: url)
            let check = try await reopened.checkLibrary()
            XCTAssertEqual(check, LibraryCheck(days: 1, originals: 1, unreadable: 1, firstIssue: day))
            do {
                let invalid = try await reopened.backup(password: "录音")
                invalid.discard()
                XCTFail("不能把已损坏的原件写进新备份")
            } catch let error as BackupSourceIssue { XCTAssertEqual(error, .original(day)) }
            do {
                let invalid = try await reopened.export(.originals, days: [day])
                invalid.discard()
                XCTFail("原件导出也要核对已有摘要")
            } catch JournalFailure.invalid {}
            let kept = try await reopened.restore(archive.file, password: "录音", repairOnly: true)
            XCTAssertEqual(kept.repaired, 0)
            XCTAssertEqual(try Data(contentsOf: url), broken)
        }
        let text = try await reopened.export(.text, days: [day])
        defer { text.discard() }
        XCTAssertTrue(try String(contentsOf: text.file, encoding: .utf8).contains("录音旁的字"))
        try FileManager.default.removeItem(at: url)
        let restored = try await reopened.restore(archive.file, password: "录音", repairOnly: true)
        XCTAssertEqual(restored.repaired, 1)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let sound = try AVAudioFile(forReading: url)
        XCTAssertEqual(Double(sound.length) / sound.fileFormat.sampleRate, recording.duration, accuracy: 0.1)
    }

    func testUnfinishedContainerDoesNotTrapWritingOrBlockMaintenance() async throws {
        let root = Sample.root()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let fixture = MediaVault(directory: root.appending(path: "Fixture"))
        let audio = try fixture.load(aacFixture(in: fixture, silent: false))
        let header = try XCTUnwrap(audio.range(of: Data("moov".utf8)))
        var fragment = audio
        fragment.replaceSubrange(header, with: Data("free".utf8))
        let day = Day(Sample.midday, zone: .gmt)
        for locked in [false, true] {
            let folder = root.appending(path: UUID().uuidString)
            let key = SymmetricKey(size: .bits256)
            let main = try JournalStore(folder: folder, access: VaultSession(locked ? key : nil))
            let writer = try locked ? WritingInbox.begin(beside: folder, publicKey: WritingEnvelope.publicKey(key)) : main
            let photo = MediaFile(name: "照片.png")
            var text = Sample.note("完整的文字")
            text.blocks.append(DiaryBlock(kind: .photo, assets: [photo]))
            try writer.media.save(Data([1, 2, 3]), as: photo)
            try await Sample.write(writer, [text])
            do {
                let broken = try RecordingDraft(store: writer, day: day)
                try fragment.write(to: broken.input)
            }
            if locked { await writer.retireWriting() }
            let notice = try await main.receiveWriting()
            XCTAssertEqual(notice, JournalStore.interruptedNotice)
            let repeated = try await main.receiveWriting()
            XCTAssertNil(repeated)
            let saved = try await main.entry(day)
            XCTAssertEqual(saved?.passages, [text])
            XCTAssertEqual(try main.media.load(photo), Data([1, 2, 3]))
            let orphan = MediaFile(name: "删除.png")
            try MediaVault(directory: main.media.directory, session: main.media.session).save(Data([3, 4]), as: orphan)
            try await main.pruneMedia()
            XCTAssertTrue(try main.media.isMissing(orphan.fileName))
            let file = try XCTUnwrap(main.media.storedFiles().first { $0.lastPathComponent.hasPrefix("Interrupted-") })
            XCTAssertEqual(try Data(contentsOf: file) == fragment, !locked)
            let archive = try await main.backup(password: "样本")
            archive.discard()
            if locked { try await main.removeProtection {} }
            else { try await main.protect(with: key) {} }
            XCTAssertEqual(try Data(contentsOf: file) == fragment, locked)
            let plain = MediaVault(directory: fixture.directory)
            let sample = fixture.directory.appending(path: "Fragment.m4a")
            try fragment.write(to: sample)
            XCTAssertEqual(try main.media.digest(file), try plain.digest(sample))
        }
    }

    func testRecoveryInTheGapBetweenRecorderStopAndSave() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = MediaVault(directory: root.appending(path: "Fixture"))
        let original = try aacFixture(in: fixture, silent: true)
        let url = root.appending(path: "Journal")
        let day = Day(Sample.midday, zone: .gmt)
        do {
            let journal = try JournalStore(folder: url)
            let record = try RecordingDraft(store: journal, day: day, began: Sample.midday, zone: .gmt)
            try FileManager.default.copyItem(at: fixture.url(for: original), to: record.input)
            let partial = record.folder.appending(path: ".\(UUID().uuidString).partial")
            try Data(repeating: 55, count: 1024).write(to: partial)
            let cancelled = try RecordingDraft(store: journal, day: day)
            try FileManager.default.copyItem(at: record.input, to: cancelled.input)
            cancelled.discard()
        }
        let journal = try JournalStore(folder: url)
        let restored = try await journal.receiveWriting() == nil
        XCTAssertTrue(restored)
        let entry = try await journal.entry(day)
        XCTAssertEqual(entry?.media.count, 1)
        let sound = try XCTUnwrap(entry?.media.first)
        XCTAssertEqual(sound.duration, 4, accuracy: 0.1)
        XCTAssertEqual(try journal.media.load(sound), try fixture.load(original))
        XCTAssertTrue(try RecordingDraft.pending(in: url).isEmpty)
    }

    func testAACDecodeAndMetering() throws {
        let vault = MediaVault(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let clip = try aacFixture(in: vault, silent: false)
        XCTAssertEqual(clip.duration, 4, accuracy: 0.08)
        XCTAssertGreaterThanOrEqual(clip.waveform.count, 39)
        XCTAssertTrue(clip.waveform.prefix(6).allSatisfy { $0 < 0.02 })
        XCTAssertGreaterThan(try XCTUnwrap(clip.waveform.dropFirst(15).max()), 0.85)
    }

    #if DEBUG
    @MainActor func testPendingPlaybackYieldsToStopAnotherWindowAndRelock() async throws {
        let vault = MediaVault(directory: Sample.root())
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let clip = try aacFixture(in: vault, silent: true)
        let left = DiaryPlayback(), right = DiaryPlayback()
        left.decodeOnly = true
        right.decodeOnly = true
        defer { left.stop(); right.stop() }

        // These taps all arrive before the pending opens run on the main actor.
        let cancelled = try XCTUnwrap(left.request(clip, in: vault, fraction: 0))
        XCTAssertTrue(left.canPause)
        XCTAssertNil(left.request(clip, in: vault, fraction: 0))
        XCTAssertTrue(cancelled.isCancelled)
        let first = try XCTUnwrap(left.request(clip, in: vault, fraction: 0.2))
        let last = try XCTUnwrap(right.request(clip, in: vault, fraction: 0.3))
        XCTAssertTrue(first.isCancelled)
        XCTAssertNil(left.fileID)
        right.seek(to: 0.6)
        left.stop()
        await cancelled.value
        await first.value
        await last.value
        XCTAssertEqual(right.fileID, clip.id)
        XCTAssertEqual(right.progress, 0.6, accuracy: 0.001)
        XCTAssertNil(right.currentEngine)

        let expired = try XCTUnwrap(vault.session.openID)
        let stale = try XCTUnwrap(right.request(clip, in: vault, fraction: 0.6))
        vault.session.lock()
        vault.session.activate(nil)
        await stale.value
        XCTAssertNil(right.fileID)
        XCTAssertNil(right.failedFileID)
        XCTAssertNil(left.failedFileID)

        // A late permission result cannot stop a newer playback request.
        let preparing = try XCTUnwrap(left.request(clip, in: vault, fraction: 0))
        XCTAssertNil(DiaryPlayback.Recording(in: vault, access: expired))
        XCTAssertFalse(preparing.isCancelled)
        let access = try XCTUnwrap(vault.session.openID)
        let recording = try XCTUnwrap(DiaryPlayback.Recording(in: vault, access: access))
        XCTAssertTrue(preparing.isCancelled)
        await preparing.value
        XCTAssertNil(left.fileID)
        XCTAssertNil(right.request(clip, in: vault, fraction: 0))
        XCTAssertNil(right.fileID)
        XCTAssertNil(right.failedFileID)
        XCTAssertTrue(recording.end())
        let resumed = try XCTUnwrap(right.request(clip, in: vault, fraction: 0))
        await resumed.value
        left.stop()
        XCTAssertEqual(right.fileID, clip.id)

        // A late pause from the first recording cannot release its successor.
        var next = DiaryPlayback.Recording(in: vault, access: access)
        XCTAssertNil(right.fileID)
        XCTAssertNil(right.currentEngine)
        XCTAssertFalse(recording.end())
        XCTAssertNil(left.request(clip, in: vault, fraction: 0))
        XCTAssertNotNil(next)

        // The global selection must not retain a disappeared sheet's claim.
        next = nil
        let after = try XCTUnwrap(left.request(clip, in: vault, fraction: 0))
        DiaryPlayback.stopCurrent()
        XCTAssertTrue(after.isCancelled)
        await after.value
        XCTAssertNil(left.fileID)
    }

    @MainActor func testHiddenPlaybackReleasesBuffersOnLockOrRemovalFromPaper() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = MediaVault(directory: root.appending(path: "Fixture"))
        let clip = try aacFixture(in: fixture, silent: true)
        let vault = MediaVault(directory: root.appending(path: "Journal"), session: VaultSession(SymmetricKey(size: .bits256)))
        try vault.save(fixture.load(clip), as: clip)
        let deck = DiaryPlayback()
        deck.decodeOnly = true
        defer { deck.stop() }
        let text = Sample.note("仍在本页")
        let audio = Passage(blocks: [DiaryBlock(kind: .audio, assets: [clip])])
        let pending = try XCTUnwrap(deck.request(clip, in: vault, fraction: 0))
        deck.pageAction([text], in: vault, hidden: false, phase: .active, covered: false).apply(to: deck)
        XCTAssertTrue(pending.isCancelled)
        await pending.value
        XCTAssertNil(deck.fileID)

        for covered in [true, false] {
            let opening = try XCTUnwrap(deck.request(clip, in: vault, fraction: 0.25))
            await opening.value
            let hidden = deck.pageAction([text, audio], in: vault, hidden: true, phase: .active, covered: false)
            XCTAssertEqual(hidden, .pause)
            hidden.apply(to: deck)
            XCTAssertGreaterThan(deck.cachedBufferBytes, 0)
            let changed = deck.pageAction(covered ? [text, audio] : [text], in: vault, hidden: true,
                                          phase: .active, covered: covered)
            XCTAssertEqual(changed, .stop)
            changed.apply(to: deck)
            XCTAssertNil(deck.fileID)
            XCTAssertNil(deck.currentEngine)
            XCTAssertNil(deck.failedFileID)
            XCTAssertEqual(deck.cachedBufferBytes, 0)
        }
    }
    #endif

    @MainActor func testPlaybackInterruptionRouteLossAndEngineReplacement() async throws {
        try XCTSkipIf(AVAudioSession.sharedInstance().isOtherAudioPlaying, "避免打断其他音频。")
        let vault = MediaVault(directory: Sample.root())
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let clip = try aacFixture(in: vault, silent: true)
        let deck = DiaryPlayback()
        defer { deck.stop() }
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        func settle() async throws {
            let deadline = ContinuousClock.now + .seconds(1)
            while deck.canPause && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(deck.canPause)
            XCTAssertNil(deck.currentEngine)
            XCTAssertEqual(deck.fileID, clip.id)
            XCTAssertNil(deck.failedFileID)
        }
        try await deck.toggle(clip, in: vault, fraction: 0.25)
        let first = try XCTUnwrap(deck.currentEngine)
        center.post(name: AVAudioSession.interruptionNotification, object: session,
                    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        try await settle()
        let saved = deck.progress
        XCTAssertGreaterThanOrEqual(saved, 0.25)
        center.post(name: AVAudioSession.interruptionNotification, object: session,
                    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                               AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue])
        await Task.yield()
        XCTAssertFalse(deck.playing)
        try await deck.toggle(clip, in: vault, fraction: saved)
        XCTAssertEqual(deck.progress, saved, accuracy: 0.001)
        XCTAssertFalse(deck.currentEngine === first)
        center.post(name: .AVAudioEngineConfigurationChange, object: first)
        center.post(name: AVAudioSession.routeChangeNotification, object: session,
                    userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue])
        await Task.yield()
        XCTAssertTrue(deck.playing)
        deck.seek(to: 0.6)
        center.post(name: AVAudioSession.routeChangeNotification, object: session,
                    userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        try await settle()
        XCTAssertGreaterThanOrEqual(deck.progress, 0.599)
        try await deck.toggle(clip, in: vault, fraction: deck.progress)
        center.post(name: .AVAudioEngineConfigurationChange, object: try XCTUnwrap(deck.currentEngine))
        try await settle()
        try await deck.toggle(clip, in: vault, fraction: deck.progress)
        deck.currentEngine?.pause()
        let observer = Task { await deck.followPlayback() }
        defer { observer.cancel() }
        try await settle()
    }

    @MainActor func testSilentPlaybackPauseSeekAndRelease() async throws {
        let vault = MediaVault(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let clip = try aacFixture(in: vault, silent: true)
        guard clip.waveform.max() == 0 else { return XCTFail("静音样本校验失败") }
        try XCTSkipIf(AVAudioSession.sharedInstance().isOtherAudioPlaying, "避免打断其他音频。")
        weak var released: DiaryPlayback?
        do {
            let deck = DiaryPlayback()
            released = deck
            defer { deck.stop() }
            let damaged = MediaFile(name: "损坏.m4a")
            try vault.save(Data(repeating: 0xff, count: 128), as: damaged)
            for _ in 0..<3 {
                do {
                    try await deck.toggle(damaged, in: vault, fraction: 0)
                    XCTFail("不能播放损坏的录音")
                } catch is CancellationError { XCTFail("损坏应明确报告") } catch { }
                XCTAssertNil(deck.fileID)
                XCTAssertEqual(deck.cachedBufferBytes, 0)
                XCTAssertFalse(deck.canPause)
            }
            try await deck.toggle(clip, in: vault, fraction: 0.10)
            XCTAssertEqual(deck.fileID, clip.id)
            XCTAssertTrue(deck.playing)
            let observer = Task { await deck.followPlayback() }
            defer { observer.cancel() }
            for position in [0.10, 0.55] {
                if position > 0.10 { deck.seek(to: position) }
                let deadline = ContinuousClock.now.advanced(by: .seconds(1))
                while deck.playing && deck.progress <= position + 0.01 && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(25))
                }
                XCTAssertGreaterThan(deck.progress, position + 0.01)
            }
            try await deck.toggle(clip, in: vault, fraction: deck.progress)
            await observer.value
            XCTAssertFalse(deck.playing)
            XCTAssertEqual(deck.fileID, clip.id)
            XCTAssertGreaterThan(deck.progress, 0.55)
            deck.seek(to: 0.35)
            try await deck.toggle(clip, in: vault, fraction: deck.progress)
            XCTAssertTrue(deck.playing)
            XCTAssertEqual(deck.progress, 0.35, accuracy: 0.001)
            deck.pause()
            let saved = deck.progress
            XCTAssertFalse(deck.playing)
            XCTAssertEqual(deck.fileID, clip.id)
            deck.pause()
            XCTAssertEqual(deck.progress, saved)
            try await deck.toggle(clip, in: vault, fraction: saved)
            XCTAssertEqual(deck.progress, saved, accuracy: 0.001)
            // Pause while a seek has handed its node to the cleanup queue.
            // Immediate resume must drain both the stop and the engine pause.
            let engine = try XCTUnwrap(deck.currentEngine)
            for position in [0.1, 0.5, 0.2, 0.7] {
                deck.seek(to: position)
                deck.pause()
                XCTAssertFalse(deck.playing)
                XCTAssertEqual(deck.progress, position, accuracy: 0.001)
                try await deck.toggle(clip, in: vault, fraction: deck.progress)
                XCTAssertTrue(deck.currentEngine === engine)
                XCTAssertTrue(engine.isRunning)
            }
            deck.seek(to: 0.3)
            // Opening a missing clip must invalidate A's queued buffers and
            // playback state, even when the new decoder never opens.
            do {
                try await deck.toggle(MediaFile(name: "缺少.m4a"), in: vault, fraction: 0)
                XCTFail("缺件不能播放")
            } catch is CancellationError { XCTFail("缺件应向用户说明原因") } catch { }
            XCTAssertFalse(deck.playing)
            XCTAssertNil(deck.fileID)
            XCTAssertEqual(deck.progress, 0)
            XCTAssertEqual(deck.cachedBufferBytes, 0)
            let starting = Task { try await deck.toggle(clip, in: vault, fraction: 0.05) }
            let seekDeadline = ContinuousClock.now + .seconds(3)
            while deck.fileID == nil && ContinuousClock.now < seekDeadline { await Task.yield() }
            XCTAssertTrue(deck.canPause)
            deck.seek(to: 0.61)
            try await starting.value
            XCTAssertTrue(deck.playing)
            XCTAssertEqual(deck.progress, 0.61, accuracy: 0.001)
            deck.stop()
            let abandoned = Task { try await deck.toggle(clip, in: vault, fraction: 0.8) }
            let openingDeadline = ContinuousClock.now + .seconds(3)
            while deck.fileID == nil && ContinuousClock.now < openingDeadline { await Task.yield() }
            XCTAssertEqual(deck.fileID, clip.id)
            deck.stop()
            try await deck.toggle(clip, in: vault, fraction: 0.2)
            do { try await abandoned.value } catch is CancellationError { }
            XCTAssertTrue(deck.playing)
            XCTAssertEqual(deck.fileID, clip.id)
            XCTAssertEqual(deck.progress, 0.2, accuracy: 0.001)
            XCTAssertNil(deck.failedFileID)
            deck.stop()
        }
        XCTAssertNil(released)
    }
    #endif

    @MainActor func testCaretFollowsFontAndCaptionKeepsItsOwnStyle() throws {
        let block = DiaryBlock(kind: .photo, text: "暮色", assets: [MediaFile(name: "桥.jpg")])
        let caption = JournalTypography.render(block).attributes(at: 0, effectiveRange: nil)
        let style = try XCTUnwrap(caption[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(style.alignment, .center)
        XCTAssertEqual(style.firstLineHeadIndent, 0)
        XCTAssertLessThan(try XCTUnwrap(caption[.font] as? UIFont).pointSize, InkParagraph.body.size)
        XCTAssertLessThan(try XCTUnwrap(caption[.foregroundColor] as? UIColor).cgColor.alpha, 1)
        var heading = JournalTypography()
        heading.apply(.paragraph(.title), reference: JournalTypography())
        let frame = CGRect(x: 0, y: 0, width: 310, height: 150)
        for attrs in [JournalTypography().attributes, caption, heading.attributes] {
            let input = InkTextView(frame: frame, textContainer: nil)
            let system = UITextView(frame: frame, textContainer: nil)
            let font = try XCTUnwrap(attrs[.font] as? UIFont)
            for view in [system, input] {
                view.attributedText = NSAttributedString(string: "暮色", attributes: attrs)
                view.selectedRange = NSRange(location: 2, length: 0)
                view.typingAttributes = attrs
                view.layoutIfNeeded()
            }
            let native = system.caretRect(for: system.endOfDocument)
            let caret = input.caretRect(for: input.endOfDocument)
            XCTAssertEqual(caret.height, font.pointSize + 2, accuracy: 0.5)
            XCTAssertEqual(caret.minX - native.midX, 0.5, accuracy: 0.2)
            XCTAssertLessThanOrEqual(caret.maxY, native.maxY + 0.1)
            XCTAssertEqual(input.caretRect(for: input.beginningOfDocument).minX,
                           system.caretRect(for: system.beginningOfDocument).minX, accuracy: 0.1)
        }
    }

    @MainActor func testDeleteAtParagraphStartAndReturnPreserveIndentation() throws {
        let cursor = InkCursor()
        var saved = DiaryBlock()
        let editor = InkEditor(block: saved, passageID: UUID(), editing: true, requested: false, cursor: cursor) { saved = $1 }
        let coordinator = editor.makeCoordinator()
        let view = InkTextView()
        view.delegate = coordinator
        coordinator.update(editor, view: view)
        coordinator.textViewDidBeginEditing(view)
        view.insertText("初雪")
        view.insertText("\n")
        view.insertText("窗外")
        view.insertText("\n")
        view.deleteBackward()
        XCTAssertEqual(view.text, "初雪\n窗外\n")
        view.insertText("远山")
        view.insertText("\n")
        view.insertText("　　归来")
        view.insertText("\n")
        view.insertText("月明")
        coordinator.textViewDidChange(view)
        XCTAssertEqual(saved.text, "初雪\n窗外\n远山\n　　归来\n　　月明")
        XCTAssertNotNil(saved.styles)
        for size: CGFloat in [16.5, 24] {
            let body = JournalTypography.render(saved, bodySize: size)
            for (word, indent) in [("初雪", true), ("窗外", true), ("远山", false), ("归来", false), ("月明", false)] {
                let index = (body.string as NSString).range(of: word).location
                guard index != NSNotFound else { return XCTFail(word) }
                let attrs = body.attributes(at: index, effectiveRange: nil)
                XCTAssertEqual(JournalTypography(attrs).paragraph, .body)
                XCTAssertEqual(JournalTypography(attrs).size, size)
                XCTAssertEqual((attrs[.paragraphStyle] as? NSParagraphStyle)?.firstLineHeadIndent, indent ? 2 * size : 0)
            }
        }

        view.selectedRange = NSRange(location: 3, length: 0)
        view.deleteBackward()
        XCTAssertEqual(view.text, saved.text)
        XCTAssertFalse(JournalTypography(view.textStorage.attributes(at: 3, effectiveRange: nil)).indented)
        XCTAssertTrue(JournalTypography(view.textStorage.attributes(at: 0, effectiveRange: nil)).indented)
        view.deleteBackward()
        XCTAssertTrue(view.text.hasPrefix("初雪窗外"))
        view.selectedRange = NSRange(location: 0, length: 2)
        view.deleteBackward()
        XCTAssertTrue(view.text.hasPrefix("窗外"))
    }

    @MainActor func testFirstKeystrokeCanCancelIndentWithoutWritingASpace() throws {
        var saved: DiaryBlock?
        let editor = InkEditor(block: DiaryBlock(), passageID: UUID(), editing: true, requested: false,
                               cursor: InkCursor()) { saved = $1 }
        let coordinator = editor.makeCoordinator()
        let view = InkTextView()
        view.delegate = coordinator
        coordinator.update(editor, view: view)
        coordinator.textViewDidBeginEditing(view)
        view.deleteBackward()
        XCTAssertNil(saved)
        XCTAssertFalse(JournalTypography(view.typingAttributes).indented)
        view.insertText("风")
        view.insertText("\n")
        view.insertText("夜")
        coordinator.textViewDidChange(view)
        let block = try XCTUnwrap(saved)
        XCTAssertEqual(block.text, "风\n夜")
        let rich = NSMutableAttributedString(attributedString: JournalTypography.render(block))
        let span = NSRange(location: 0, length: 1)
        let style = JournalTypography(rich.attributes(at: 0, effectiveRange: nil))
        _ = JournalTypography.format(.bold, in: rich, selection: span, style: style)
        let updated = DiaryBlock(text: block.text, styles: JournalTypography.styles(rich))
        let read = JournalTypography.render(updated)
        for i in [0, 2] {
            let run = JournalTypography(read.attributes(at: i, effectiveRange: nil))
            XCTAssertFalse(run.indented)
            XCTAssertEqual(run.paragraph, .body)
            XCTAssertEqual(run.bold, i == 0)
        }
    }

    @MainActor func testModelMergeDuringCompositionCannotLoseFollowingStyledText() throws {
        let cursor = InkCursor(), view = UITextView()
        let left = DiaryBlock(text: "雨")
        let photo = DiaryBlock(kind: .photo, assets: [MediaFile(name: "图.jpg")])
        let text = String(repeating: "后文", count: 250)
        let right = DiaryBlock(text: text, styles: [TextRun(start: 0, length: 2, bold: true)])
        var note = Passage(blocks: [left, photo, right])
        var editor = InkEditor(block: left, passageID: note.id, editing: true, requested: false, cursor: cursor) { previous, updated in
            note.replaceText(updated, replacing: previous, at: .now)
        }
        let delegate = editor.makeCoordinator()
        delegate.update(editor, view: view)
        delegate.textViewDidBeginEditing(view)
        view.setMarkedText("ye", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertNotNil(view.markedTextRange)
        delegate.textViewDidChange(view)
        _ = note.changeAttachment(photo.id, .remove(photo.assets[0].id))
        editor.block = note.blocks[0]
        delegate.update(editor, view: view)
        view.unmarkText()
        delegate.textViewDidEndEditing(view)
        XCTAssertTrue(note.blocks[0].text.hasSuffix(text))
        XCTAssertEqual(note.blocks[0].styles?.first?.bold, true)
        XCTAssertEqual(view.text, note.blocks[0].text)
    }

    @MainActor func testRemovingPhotoSettlesMarkedTextAndRejectsLateCallback() throws {
        let cursor = InkCursor(), view = UITextView()
        let left = DiaryBlock(text: "前"), image = MediaFile(name: "图.jpg")
        let photo = DiaryBlock(kind: .photo, assets: [image])
        let right = DiaryBlock(text: "后", styles: [TextRun(start: 0, length: 1, underline: true)])
        var note = Passage(blocks: [left, photo, right])
        let editor = InkEditor(block: left, passageID: note.id, editing: true, requested: false, cursor: cursor) {
            note.replaceText($1, replacing: $0, at: .now)
        }
        let delegate = editor.makeCoordinator()
        delegate.update(editor, view: view)
        view.delegate = delegate
        delegate.textViewDidBeginEditing(view)
        view.setMarkedText("中", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertEqual(note.blocks[0], left)
        cursor.editor?.settleComposition()
        XCTAssertNil(view.markedTextRange)
        XCTAssertEqual(note.blocks[0].text, "前中")
        _ = note.changeAttachment(photo.id, .remove(image.id))
        view.text = "前"
        delegate.textViewDidEndEditing(view)
        XCTAssertEqual(note.blocks.count, 1)
        XCTAssertEqual(note.blocks[0].text, "前中后")
        XCTAssertEqual(note.blocks[0].styles?.last?.underline, true)
    }

    @MainActor func testChineseMarkedTextWaitsForCandidateAndKeepsParagraphIndent() {
        let cursor = InkCursor()
        var saved = [DiaryBlock]()
        let editor = InkEditor(block: DiaryBlock(), passageID: UUID(), editing: true,
                               requested: false, cursor: cursor) { saved.append($1) }
        let delegate = editor.makeCoordinator()
        let view = UITextView()
        delegate.update(editor, view: view)
        delegate.textViewDidBeginEditing(view)
        view.setMarkedText("jin", selectedRange: NSRange(location: 3, length: 0))
        XCTAssertNotNil(view.markedTextRange)
        delegate.textViewDidChange(view)
        XCTAssertTrue(saved.isEmpty)
        view.setMarkedText("今", selectedRange: NSRange(location: 1, length: 0))
        view.unmarkText()
        view.insertText("天又下雨了。\n晚点再出门。")
        delegate.textViewDidChange(view)
        let expected = "今天又下雨了。\n晚点再出门。"
        XCTAssertEqual(saved.map(\.text), [expected])
        guard let block = saved.first, block.text == expected else { return }
        let page = JournalTypography.render(block)
        for index in [0, 7] {
            let paragraph = page.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
            XCTAssertEqual(paragraph?.firstLineHeadIndent, InkParagraph.body.size * 2)
        }
        if SkyPlatform.largeScreen {
            // The margin palette stays usable with a candidate underlined.
            view.setMarkedText("明", selectedRange: NSRange(location: 1, length: 0))
            XCTAssertNotNil(view.markedTextRange)
            delegate.apply(.bold)
            XCTAssertNil(view.markedTextRange)
            XCTAssertEqual(saved.last?.text, expected + "明")
            XCTAssertTrue(saved.last?.styles?.last?.bold == true)
            XCTAssertEqual(view.selectedRange, NSRange(location: (expected as NSString).length + 1, length: 0))
        }
    }

    @MainActor func testOnlyCurrentEditorGetsTheNextFrameFocus() async throws {
        final class FocusProbe: UITextView {
            var attempts = 0
            override func becomeFirstResponder() -> Bool { attempts += 1; return true }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let cursor = InkCursor()
        let id = UUID()
        let inputs = [DiaryBlock(text: "第一段"), DiaryBlock(text: "第二段")].map { block in
            InkEditor(block: block, passageID: id, editing: true, requested: true, cursor: cursor) { _, _ in }
        }
        let probes = [FocusProbe(), FocusProbe()]
        let delegates = inputs.map { $0.makeCoordinator() }
        for index in inputs.indices {
            window.addSubview(probes[index])
            cursor.focus(passage: id, block: inputs[index].block.id, fromStart: true)
            delegates[index].update(inputs[index], view: probes[index])
            delegates[index].focusWhenReady()
        }
        XCTAssertEqual(probes.map(\.attempts), [0, 0])
        let deadline = ContinuousClock.now + .seconds(3)
        while cursor.wantsFocus != nil && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(probes.map(\.attempts), [0, 1])
        XCTAssertEqual(probes[1].selectedRange.location, 0)
        XCTAssertNil(cursor.wantsFocus)
    }

    @MainActor func testEditorCoordinatorCanBeReleasedAfterFocusing() async {
        weak var prior: InkCoordinator?
        weak var priorCursor: InkCursor?
        autoreleasepool {
            let cursor = InkCursor()
            let input = InkEditor(block: DiaryBlock(), passageID: UUID(), editing: true,
                                  requested: false, cursor: cursor) { _, _ in }
            let delegate = input.makeCoordinator()
            let view = UITextView()
            delegate.update(input, view: view)
            delegate.textViewDidBeginEditing(view)
            prior = delegate
            priorCursor = cursor
        }
        XCTAssertNil(prior)
        XCTAssertNil(priorCursor)
    }

    func testExtendedRGBZoomTilesKeepPrimariesAtEightBits() throws {
        let cases: [(CFString, CFString)] = [
            (CGColorSpace.extendedSRGB, CGColorSpace.sRGB),
            (CGColorSpace.extendedLinearSRGB, CGColorSpace.linearSRGB),
            (CGColorSpace.extendedDisplayP3, CGColorSpace.displayP3),
            (CGColorSpace.extendedLinearDisplayP3, CGColorSpace.linearDisplayP3),
            (CGColorSpace.displayP3, CGColorSpace.displayP3),
            (CGColorSpace.genericGrayGamma2_2, CGColorSpace.sRGB)
        ]
        for (original, expected) in cases {
            let source = try XCTUnwrap(CGColorSpace(name: original))
            let tile = try XCTUnwrap(DiaryImages.regionContext(width: 73, height: 42, source: source))
            let space = try XCTUnwrap(tile.colorSpace)
            XCTAssertFalse(CGColorSpaceUsesExtendedRange(space))
            XCTAssertEqual(space.name, expected)
            XCTAssertEqual(tile.bitsPerComponent, 8)
            XCTAssertEqual(tile.bitsPerPixel, 32)
            tile.setFillColor(red: 0.9, green: 0.3, blue: 0.2, alpha: 0.5)
            tile.fill(CGRect(x: 0, y: 0, width: 73, height: 42))
            let image = try XCTUnwrap(tile.makeImage())
            XCTAssertEqual(image.width, 73)
            XCTAssertEqual(image.height, 42)
        }
    }

    @MainActor func testMultiChunkPhotoImportFromProviderFilePreservesTheOriginal() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = MediaVault(directory: root.appending(path: "Media"),
                               session: VaultSession(SymmetricKey(size: .bits256)))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appending(path: "照片.tiff")
        let image = try XCTUnwrap(CGContext(data: nil, width: 1024, height: 820, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        image.setFillColor(UIColor.systemPurple.cgColor)
        image.fill(CGRect(x: 0, y: 0, width: 1024, height: 820))
        let type = UTType.tiff.identifier
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        let metadata = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]]
        CGImageDestinationAddImage(output, try XCTUnwrap(image.makeImage()), metadata as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let size = try FileFrames.regularSize(url)
        XCTAssertGreaterThan(size, UInt64(2 * FileFrames.chunk))
        let provider = NSItemProvider()
        provider.registerFileRepresentation(forTypeIdentifier: type, fileOptions: [], visibility: .all) { complete in
            complete(url, false, nil)
            return nil
        }
        let file = try await DiaryImages.importPhoto(provider, in: vault)
        XCTAssertEqual(file.width, 1024)
        XCTAssertEqual(file.height, 820)
        XCTAssertEqual(try FileFrames.regularSize(vault.url(for: file)), try FileFrames.encryptedSize(size))
        XCTAssertEqual(try vault.load(file), try Data(contentsOf: url))
        XCTAssertFalse(vault.hasActiveWrites)
    }

    @MainActor func testImageFormatsHighResRegionAndZoomPreservation() async throws {
        defer { DiaryImages.purgeAll() }
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        for locked in [false, true] {
            let vault = MediaVault(directory: root.appending(path: locked ? "locked" : "plain"),
                                   session: VaultSession(locked ? SymmetricKey(size: .bits256) : nil))
            // PNG with transparent margin (drawing)
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            fmt.opaque = false
            let png = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80), format: fmt).pngData { ctx in
                UIColor.systemOrange.setFill()
                ctx.fill(CGRect(x: 20, y: 20, width: 40, height: 40))
            }
            fmt.opaque = true
            let jpg = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 160), format: fmt).jpegData(withCompressionQuality: 0.85) { ctx in
                UIColor.systemTeal.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
            }
            let heicData: Data? = {
                let mut = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(mut, UTType.heic.identifier as CFString, 1, nil),
                      let cg = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 120), format: fmt).image(actions: { ctx in
                          UIColor.systemIndigo.setFill()
                          ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
                      }).cgImage else { return nil }
                CGImageDestinationAddImage(dest, cg, nil)
                guard CGImageDestinationFinalize(dest) else { return nil }
                return mut as Data
            }()

            do {
                let samples: [(UTType, Data?)] = [(.png, png), (.jpeg, jpg), (.heic, heicData)]
                for (type, bytes) in samples {
                    guard let bytes else { continue }
                    let provider = NSItemProvider()
                    provider.registerDataRepresentation(for: type, visibility: .all) { completion in
                        completion(bytes, nil)
                        return nil
                    }
                    let received = try await DiaryImages.importPhoto(provider, in: vault)
                    XCTAssertEqual(try vault.load(received), bytes)
                }
            }
            let storedPng = try await DiaryImages.store(png, in: vault, drawing: true)
            let storedJpg = try await DiaryImages.store(jpg, in: vault)
            XCTAssertEqual(try vault.load(storedPng), png)
            XCTAssertEqual(try vault.load(storedJpg), jpg)
            let decPng = try await DiaryImages.load(storedPng, in: vault, pixels: 90, cacheResult: false)
            XCTAssertEqual(decPng.width, 90)
            XCTAssertEqual(decPng.height, 60)
            XCTAssertNotEqual(decPng.alphaInfo, .none)
            let decJpg = try await DiaryImages.load(storedJpg, in: vault, pixels: 120, cacheResult: false)
            XCTAssertEqual(decJpg.width, 120)
            XCTAssertEqual(decJpg.height, 80)

            if let heicData {
                let storedHeic = try await DiaryImages.store(heicData, in: vault)
                XCTAssertEqual(try vault.load(storedHeic), heicData)
                let decHeic = try await DiaryImages.load(storedHeic, in: vault, pixels: 80, cacheResult: false)
                XCTAssertEqual(decHeic.width, 80)
                let heicTile = try await DiaryImages.loadRegion(storedHeic, in: vault,
                    normalizedRect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), maxPixels: 100)
                XCTAssertEqual(heicTile.width, 80)
                XCTAssertEqual(heicTile.height, 60)
            }
        }

        // Oversized (> 4096 px) high-frequency checkerboard region crop stays sharp and bounded.
        let vault = MediaVault(directory: root.appending(path: "region"),
                               session: VaultSession(SymmetricKey(size: .bits256)))
        let w = 4800, h = 3600
        let space = CGColorSpaceCreateDeviceRGB()
        var rawPixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let on = ((x / 4) + (y / 4)) % 2 == 0
                let v: UInt8 = on ? 245 : 15
                let i = (y * w + x) * 4
                rawPixels[i] = v; rawPixels[i + 1] = v; rawPixels[i + 2] = v; rawPixels[i + 3] = 255
            }
        }
        let bigData = try rawPixels.withUnsafeMutableBytes { buf -> Data in
            let ctx = try XCTUnwrap(CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                              bytesPerRow: w * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let cg = try XCTUnwrap(ctx.makeImage())
            let out = NSMutableData()
            let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, cg, nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
            return out as Data
        }
        let bigFile = try await DiaryImages.store(bigData, in: vault)
        let reader = ImageRegionReader()
        let region = try await DiaryImages.loadRegion(bigFile, in: vault,
                                                      normalizedRect: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
                                                      maxPixels: 960, reader: reader)
        _ = try await DiaryImages.loadRegion(bigFile, in: vault, normalizedRect: CGRect(x: 0.35, y: 0.3, width: 0.1, height: 0.1),
                                             maxPixels: 480, reader: reader)
        let opens = await reader.openCount
        XCTAssertEqual(opens, 1)
        XCTAssertLessThanOrEqual(max(region.width, region.height), 960)
        XCTAssertLessThan(region.bytesPerRow * region.height, 8 << 20)
        let providerData = try XCTUnwrap(region.dataProvider?.data) as Data
        var minLuma: UInt8 = 255, maxLuma: UInt8 = 0
        for i in stride(from: 0, to: min(providerData.count, 40_000), by: 4) {
            minLuma = min(minLuma, providerData[i])
            maxLuma = max(maxLuma, providerData[i])
        }
        XCTAssertGreaterThan(Int(maxLuma) - Int(minLuma), 140)

        // PhotoZoomView preserves zoomScale and contentOffset across image swap.
        let zoomView = PhotoZoomView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        zoomView.maximumZoomScale = 5
        zoomView.delegate = zoomView
        zoomView.addSubview(zoomView.photo)
        let low = try await DiaryImages.load(bigFile, in: vault, pixels: 600, cacheResult: false)
        zoomView.photo.image = UIImage(cgImage: low)
        zoomView.layoutIfNeeded()
        var destination: CGRect?
        zoomView.onZoomChange = { _, scale, area, target in
            XCTAssertEqual(scale, 2.5)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).contains(area))
            destination = target
        }
        zoomView.zoomIn(at: CGPoint(x: 389, y: 440))
        XCTAssertLessThanOrEqual(try XCTUnwrap(destination).maxX, 390)
        XCTAssertEqual(zoomView.zoomScale, 1, "目标区域还未就绪，不得先放大底图")
        zoomView.onZoomChange = nil

        let window = zoomView.bounds.size
        let portrait = MediaFile(name: "portrait.jpg", width: 1500, height: 4000)
        XCTAssertEqual(DiaryImages.previewPixels(for: window, file: portrait, scale: 3), 844 * 3)
        XCTAssertEqual(DiaryImages.previewPixels(for: window, file: bigFile, scale: 3), 390 * 3)
        XCTAssertEqual(DiaryImages.previewPixels(for: window, file: MediaFile(name: "legacy.jpg"), scale: 3), 844 * 3)
        let presentation = PhotoPresentation(file: bigFile, drawing: false, image: low)
        let area = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        try await presentation.prepare(in: vault, size: zoomView.bounds.size, scale: 3, zoom: 5, rect: area)
        let prepared = try XCTUnwrap(presentation.tile)
        XCTAssertEqual(prepared.rect, area)
        XCTAssertEqual(prepared.image.width, 960)
        try await presentation.prepare(in: vault, size: zoomView.bounds.size, scale: 3, zoom: 5,
                                       rect: area.offsetBy(dx: 0.01, dy: 0),
                                       visible: area.insetBy(dx: 0.015, dy: 0.015).offsetBy(dx: 0.01, dy: 0))
        XCTAssertTrue(presentation.tile?.image === prepared.image)
        try await presentation.prepare(in: vault, size: zoomView.bounds.size, scale: 3, zoom: 5, rect: area)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        defer {
            ResourceLimits.shared.refresh(memoryPressure: false)
            DiaryImages.setConstrained(false)
        }
        XCTAssertTrue(presentation.image === low)
        XCTAssertTrue(presentation.tile?.image === prepared.image)
        presentation.clear()
        XCTAssertNil(presentation.image)
        XCTAssertNil(presentation.tile)
        await presentation.restore(in: vault, size: zoomView.bounds.size, scale: 3)
        XCTAssertNotNil(presentation.image)
        XCTAssertEqual(presentation.tile?.rect, area)
        XCTAssertEqual(presentation.tile?.image.width, 960)
        zoomView.zoomScale = 2.75
        zoomView.contentOffset = CGPoint(x: 210, y: 340)
        zoomView.applyZoomedImage(region)
        XCTAssertEqual(zoomView.zoomScale, 2.75, accuracy: 0.001)
        XCTAssertEqual(zoomView.contentOffset.x, 210, accuracy: 0.001)
        XCTAssertEqual(zoomView.contentOffset.y, 340, accuracy: 0.001)
    }

    @MainActor func testZoomRegionMatchesImageIOInEveryOrientation() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = MediaVault(directory: root, session: VaultSession(SymmetricKey(size: .bits256)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let fixture = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 96), format: format)
            .image { ctx in
                for y in 0..<6 {
                    for x in 0..<8 {
                        UIColor(red: CGFloat(x) / 7, green: CGFloat(y) / 5, blue: 0.25, alpha: 1).setFill()
                        ctx.fill(CGRect(x: x * 16, y: y * 16, width: 16, height: 16))
                    }
                }
            }
        let raw = try XCTUnwrap(fixture.cgImage)
        func pixels(_ image: CGImage) throws -> [UInt8] {
            let buffer = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            buffer.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let start = try XCTUnwrap(buffer.data).assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: start, count: image.width * image.height * 4))
        }
        let region = CGRect(x: 0.125, y: 0.25, width: 0.625, height: 0.625)
        for orientation in 1...8 {
            let bytes = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, raw, [kCGImagePropertyOrientation: orientation] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            let file = try await DiaryImages.store(bytes as Data, in: vault)
            XCTAssertEqual(file.width, orientation < 5 ? 128 : 96)
            let full = try await DiaryImages.load(file, in: vault, pixels: 128, cacheResult: false)
            let rect = region.applying(CGAffineTransform(scaleX: CGFloat(full.width), y: CGFloat(full.height)))
            let expected = try XCTUnwrap(full.cropping(to: rect))
            let tile = try await DiaryImages.loadRegion(file, in: vault, normalizedRect: region, maxPixels: 128)
            XCTAssertEqual(tile.width, expected.width)
            XCTAssertEqual(tile.height, expected.height)
            let error = try zip(pixels(tile), pixels(expected)).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            XCTAssertLessThan(error, tile.width * tile.height * 4 * 3, "EXIF \(orientation)")
        }
    }

    @MainActor func testBitmapCacheBudgetCoalescingAndLockPurge() async throws {
        defer {
            DiaryImages.setConstrained(false)
            DiaryImages.purgeAll()
        }
        DiaryImages.purgeAll()
        DiaryImages.setConstrained(false)
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = VaultSession(SymmetricKey(size: .bits256))
        let vault = MediaVault(directory: root, session: session)

        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let payload = UIGraphicsImageRenderer(size: CGSize(width: 1400, height: 1400), format: fmt).jpegData(withCompressionQuality: 0.7) { ctx in
            UIColor.systemBrown.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1400, height: 1400))
        }
        var files: [MediaFile] = []
        for _ in 0..<8 {
            files.append(try await DiaryImages.store(payload, in: vault))
        }
        // Coalesce concurrent requests for the same key.
        let same = files[0]
        let images = try await withThrowingTaskGroup(of: CGImage.self) { group in
            for _ in 0..<4 {
                group.addTask { try await DiaryImages.load(same, in: vault, pixels: 1200) }
            }
            var out: [CGImage] = []
            for try await cg in group { out.append(cg) }
            return out
        }
        XCTAssertEqual(images.count, 4)
        XCTAssertTrue(images.allSatisfy { $0 === images[0] })

        // Hold the detail slot across a suspension. A second crop must wait,
        // and cancelling queued work must not release the first reservation.
        actor Probe {
            var active = 0
            var peak = 0
            var blocked = true
            func release() -> Int { blocked = false; return active }
            func enter() async throws {
                active += 1
                peak = max(peak, active)
                defer { active -= 1 }
                let deadline = ContinuousClock.now + .seconds(2)
                while blocked, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            }
        }
        let probe = Probe()
        try await DiaryImages.$beforeDecode.withValue({ file in
            if file.id == same.id { try await probe.enter() }
        }) {
            let rect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
            let first = Task { try await DiaryImages.loadRegion(same, in: vault, normalizedRect: rect, maxPixels: 600) }
            let deadline = ContinuousClock.now + .seconds(1)
            while await probe.active == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            let tasks = [first] + (0..<4).map { _ in
                Task { try await DiaryImages.loadRegion(same, in: vault, normalizedRect: rect, maxPixels: 600) }
            }
            await Task.yield()
            tasks[2].cancel()
            let thumb = try await DiaryImages.load(files[1], in: vault, pixels: 512)
            let active = await probe.release()
            XCTAssertEqual(thumb.width, 512)
            XCTAssertEqual(active, 1, "普通缩略图不应排在高清细节队列后")
            for (i, task) in tasks.enumerated() {
                do {
                    let tile = try await task.value
                    XCTAssertNotEqual(i, 2)
                    XCTAssertEqual(tile.width, 600)
                } catch is CancellationError { XCTAssertEqual(i, 2) }
            }
        }
        let peak = await probe.peak
        XCTAssertEqual(peak, 1)

        // Load > 32 MiB worth of 1200x1200 bitmaps (~5.5 MiB each) -> budget caps totalBytes <= 32 MiB.
        for f in files {
            _ = try await DiaryImages.load(f, in: vault, pixels: 1200)
            XCTAssertLessThanOrEqual(DiaryImages.cachedBytes, 32 << 20)
        }
        // Memory pressure tightens budget to 12 MiB immediately.
        DiaryImages.setConstrained(true)
        XCTAssertLessThanOrEqual(DiaryImages.cachedBytes, 12 << 20)

        DiaryImages.trim(keeping: [files[0].id])
        for f in files.prefix(5) {
            _ = try await DiaryImages.load(f, in: vault, pixels: 1200)
        }
        XCTAssertNotNil(DiaryImages.cached(files[0], in: vault, pixels: 1200))
        XCTAssertLessThanOrEqual(DiaryImages.cachedBytes, 12 << 20)

        // Purge & lock clears cache and prevents in-flight tasks from refilling.
        let pending = Task { try await DiaryImages.load(files[1], in: vault, pixels: 1100) }
        session.lock()
        DiaryImages.purgeAll()
        XCTAssertEqual(DiaryImages.cachedBytes, 0)
        _ = try? await pending.value
        XCTAssertEqual(DiaryImages.cachedBytes, 0)
        XCTAssertNil(DiaryImages.cached(files[1], in: vault, pixels: 1100))
    }

    @MainActor func testColdPhotoHandoffCanFailBeRetargetedAndResize() async throws {
        let root = Sample.root()
        defer {
            ResourceLimits.shared.refresh(memoryPressure: false)
            DiaryImages.setConstrained(false)
            DiaryImages.purgeAll()
            try? FileManager.default.removeItem(at: root)
        }
        let store = try JournalStore(folder: root, access: VaultSession(SymmetricKey(size: .bits256)))
        let pixels = UIGraphicsImageRenderer(size: CGSize(width: 720, height: 480)).jpegData(withCompressionQuality: 0.8) {
            UIColor.systemBrown.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 720, height: 480))
        }
        let file = try await DiaryImages.store(pixels, in: store.media)
        let now = Date()
        let day = Day(now, zone: .current)
        let ticket = try await store.begin(day, at: now)
        let picture = Passage(beganAt: now, blocks: [DiaryBlock(kind: .photo, assets: [file])])
        _ = try await store.save([picture], in: ticket, revision: 1, mode: .finish, at: now)
        let earlier = now.addingTimeInterval(-3 * 86_400)
        let older = try await Sample.write(store, [Sample.note("清晰的原页", at: earlier)], at: earlier, mode: .seal)
        let book = Notebook(store: store, locate: false)
        book.pausePredictions(true)
        try await book.load()
        try await book.read(older.day)

        let failure: @Sendable (MediaFile) async throws -> Void = { _ in throw JournalFailure.unavailableMedia }
        try await DiaryImages.$beforeDecode.withValue(failure) {
            do { try await book.read(day); XCTFail() } catch JournalFailure.unavailableMedia { }
            do { try await book.start(day); XCTFail() } catch JournalFailure.unavailableMedia { }
        }
        XCTAssertEqual(book.page?.day, older.day)
        let abandoned = await store.session
        XCTAssertNil(abandoned)
        XCTAssertFalse(book.writing)

        // Change the requested day while the first cold bitmap is still
        // waiting. Deliver its old result after the second request.
        let retarget: @Sendable (MediaFile) async throws -> Void = { _ in
            try await book.read(older.day)
        }
        do {
            try await DiaryImages.$beforeDecode.withValue(retarget) { try await book.read(day) }
            XCTFail("迟到的图片不能打开已取消的日期")
        } catch is CancellationError { }
        XCTAssertEqual(book.page?.day, older.day)
        DiaryImages.purgeAll()
        let resize: @Sendable (MediaFile) async throws -> Void = { _ in
            await MainActor.run {
                XCTAssertEqual(book.page?.day, older.day)
                book.updateViewport(size: CGSize(width: 320, height: 640), scale: 2)
                NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
                NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
            }
        }
        try await DiaryImages.$beforeDecode.withValue(resize) { try await book.read(day) }
        XCTAssertTrue(DiaryImages.constrained)
        XCTAssertEqual(book.page?.day, day)
        let targets = DiaryComposer.mediaTargets(in: book.visible, width: 320, viewportHeight: 640, scale: 2)
        let target = try XCTUnwrap(targets.first)
        let image = try XCTUnwrap(book.firstScreen?.image(file, in: store.media, pixels: target.pixels))
        XCTAssertEqual(max(image.width, image.height), target.pixels, accuracy: 1)
        try await book.start(day)
        DiaryImages.purgeAll()
        var edited = book.passages
        edited[0].blocks[0].text = "刚改的图注"
        book.replace(edited)
        // Simulate deactivation inside the real busy handoff, before the
        // normal autosave deadline. The eventual failure must not seal it.
        func leaveWhilePreparing(_ original: Day, expecting text: String,
                                 action: @MainActor @escaping () async throws -> Void) async throws {
            let leave: @Sendable (MediaFile) async throws -> Void = { _ in
                await MainActor.run {
                    XCTAssertTrue(book.busy)
                    book.preserveDraft()
                }
                for _ in 0..<50 {
                    let draft = try await store.entry(original)
                    if draft?.passages.first?.blocks.first?.text == text {
                        XCTAssertNil(draft?.sealedAt)
                        throw JournalFailure.unavailableMedia
                    }
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTFail("备图时切走应立即存稿")
                throw JournalFailure.unavailableMedia
            }
            book.notice = nil
            DiaryImages.$beforeDecode.withValue(leave) { book.perform(action) }
            for _ in 0..<150 where book.busy { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(book.busy)
            XCTAssertEqual(book.notice, JournalFailure.unavailableMedia.localizedDescription)
            XCTAssertEqual(book.session?.day, original)
            XCTAssertEqual(book.sealCount, 0)
        }
        try await leaveWhilePreparing(day, expecting: "刚改的图注") { try await book.finish(sealing: true) }
        try await book.finish()
        XCTAssertFalse(book.writing)
        XCTAssertEqual(book.page?.media, [file])

        let yesterday = WritingWindow(now: now).yesterday
        try await book.start(yesterday)
        book.replace([Sample.note("换日前刚写下的文字", at: now)])
        let previous = book.session?.id
        DiaryImages.purgeAll()
        try await leaveWhilePreparing(yesterday, expecting: "换日前刚写下的文字") { try await book.switchTo(day) }
        XCTAssertEqual(book.session?.id, previous)
        let duringSwitch: @Sendable (MediaFile) async throws -> Void = { _ in
            let changed = await MainActor.run {
                XCTAssertEqual(book.session?.id, previous)
                XCTAssertEqual(book.page?.day, yesterday)
                guard book.displayScale == 2 else { return false }
                book.updateViewport(size: book.availableSize, scale: 3)
                return true
            }
            if changed { throw JournalFailure.unavailableMedia }
        }
        try await DraftProgress.$didCommit.withValue({
            book.updateViewport(size: CGSize(width: 375, height: 640), scale: 3)
        }) {
            try await DiaryImages.$beforeDecode.withValue(duringSwitch) { try await book.switchTo(day) }
        }
        XCTAssertEqual(book.session?.day, day)
        let editorTargets = DiaryComposer.mediaTargets(in: book.visible, width: 375, viewportHeight: 640,
                                                       scale: 3, editing: true)
        let editorPixels = try XCTUnwrap(editorTargets.first?.pixels)
        let editorImage = try XCTUnwrap(book.firstScreen?.image(file, in: store.media, pixels: editorPixels))
        XCTAssertEqual(editorImage.width, editorPixels, accuracy: 1)
        let saved = try await store.entry(yesterday)
        XCTAssertEqual(saved?.passages.first?.blocks.first?.text, "换日前刚写下的文字")
        try await book.finish()
    }

    @MainActor func testCommittedPageRefitsWithoutReopeningTheSavedDraft() async throws {
        let root = Sample.root()
        defer { DiaryImages.purgeAll(); try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root)
        let book = Notebook(store: store, locate: false)
        book.pausePredictions(true)
        let today = WritingWindow().today, yesterday = WritingWindow().yesterday
        let png = UIGraphicsImageRenderer(size: CGSize(width: 720, height: 480)).pngData { _ in }
        let file = try await DiaryImages.store(png, in: store.media)
        let intro = (1...5).map { DiaryBlock(text: "第 \($0) 行") }
        let note = Passage(beganAt: .now, blocks: intro + [DiaryBlock(kind: .photo, assets: [file])])
        let full = CGSize(width: 390, height: 850)
        book.updateViewport(size: CGSize(width: 390, height: 180), scale: 2)
        try await book.start(today)
        book.replace([note])
        // Before the keyboard retreats the reading preview has no visible image.
        try await DraftProgress.$didCommit.withValue({ book.updateViewport(size: full, scale: 2) }) {
            try await book.finish()
        }
        let row = try XCTUnwrap(DiaryComposer.mediaTargets(in: book.visible, width: full.width,
                                                            viewportHeight: full.height, scale: 2).first)
        XCTAssertNotNil(book.firstScreen?.image(file, in: store.media, pixels: row.pixels))

        try await book.start(yesterday)
        book.replace([Sample.note("换日前", at: .now)])
        do {
            try await DraftProgress.$didCommit.withValue({
                store.media.session.lock()
                store.media.session.activate(nil)
            }) { try await book.switchTo(today) }
            XCTFail("旧授权不能打开目标日")
        } catch is CancellationError {}
        let abandoned = await store.session
        XCTAssertNil(abandoned)
        XCTAssertNil(book.session)
        XCTAssertNil(book.firstScreen)
        let previous = try await store.entry(yesterday)
        XCTAssertEqual(previous?.passages.first?.plainText, "换日前")

        try await book.start(today)
        var edited = book.passages
        edited[0].blocks[0].text = "封存前"
        book.replace(edited)
        try await DraftProgress.$didCommit.withValue({ book.updateViewport(size: full, scale: 3) }) {
            try await DiaryImages.$beforeDecode.withValue({ _ in
                guard await book.displayScale == 3 else { return }
                await book.flush()
                throw JournalFailure.unavailableMedia
            }) { try await book.finish(sealing: true) }
        }
        XCTAssertFalse(book.writing)
        XCTAssertEqual(book.sealCount, 1)
        XCTAssertNil(book.notice)
        XCTAssertNil(book.firstScreen)
        let saved = try await store.entry(today)
        XCTAssertNotNil(saved?.sealedAt)
        XCTAssertEqual(saved?.passages.first?.blocks.first?.text, "封存前")
        XCTAssertEqual(book.page, saved)
    }

    @MainActor func testLargePortraitsSurviveFirstFrameUnderMemoryPressure() async throws {
        let root = Sample.root()
        defer {
            DiaryImages.setConstrained(false)
            DiaryImages.purgeAll()
            try? FileManager.default.removeItem(at: root)
        }
        DiaryImages.purgeAll()
        DiaryImages.setConstrained(true)
        let store = try JournalStore(folder: root, access: VaultSession(SymmetricKey(size: .bits256)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 1100, height: 1650)
        let bytes = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.75) { context in
            UIColor.brown.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        var passages = [Passage]()
        for _ in 0..<3 {
            let photo = try await DiaryImages.store(bytes, in: store.media)
            passages.append(Passage(beganAt: Sample.midday, modifiedAt: Sample.midday,
                                    blocks: [DiaryBlock(kind: .photo, assets: [photo])]))
        }
        try await Sample.write(store, passages, at: Sample.midday, mode: .seal)
        let book = Notebook(store: store, locate: false)
        book.pausePredictions(true)
        book.updateViewport(size: CGSize(width: 440, height: 850), scale: 3)
        try await book.read(Day(Sample.midday, zone: .gmt))
        let visible = DiaryComposer.mediaTargets(in: book.visible, width: 440, viewportHeight: 850,
                                                  scale: 3, yRange: 0...850)
        XCTAssertEqual(visible.count, 2)
        XCTAssertLessThanOrEqual(DiaryImages.cachedBytes, 12 << 20)
        // Smaller iPad picture rows can both fit in the LRU. A full-size
        // preview from another page forces eviction on both platforms.
        let next = try XCTUnwrap(passages.last?.blocks.first?.assets.first)
        DiaryImages.trim(keeping: [next.id])
        _ = try await DiaryImages.load(next, in: store.media, pixels: 1650)
        XCTAssertLessThanOrEqual(DiaryImages.cachedBytes, 12 << 20)
        // At least one portrait has left the LRU. Both must still be ready
        // before the first geometry callback, even after the cache is trimmed.
        XCTAssertTrue(visible.contains { DiaryImages.cached($0.file, in: store.media, pixels: $0.pixels) == nil })
        let frame = try XCTUnwrap(book.firstScreen)
        DiaryImages.trim(keeping: [], aggressive: true)
        XCTAssertEqual(DiaryImages.cachedBytes, 0)
        for item in visible {
            let image = try XCTUnwrap(frame.image(item.file, in: store.media, pixels: item.pixels))
            XCTAssertEqual(max(image.width, image.height), item.pixels, accuracy: 1)
            XCTAssertTrue(frame.image(item.file, in: store.media, pixels: item.pixels, take: true) === image)
            XCTAssertNil(frame.image(item.file, in: store.media, pixels: item.pixels))
        }
        try await book.read(Day(Sample.midday, zone: .gmt))
        let pending = try XCTUnwrap(book.firstScreen)
        let first = try XCTUnwrap(visible.first)
        store.media.session.lock()
        XCTAssertNil(pending.image(first.file, in: store.media, pixels: first.pixels))
        book.close()
        XCTAssertNil(book.firstScreen)
    }

    @MainActor func testLookaheadRemeasuresOnlyChangedTextAndMatchesFullLayout() {
        let defaults = UserDefaults.standard
        let key = JournalFace.preference
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }
        defaults.set(JournalFace.kai.rawValue, forKey: key)
        var notes = (0..<15).map { i in Sample.note(String(i) + String(repeating: "夜雨细细，沿路灯光 2026。", count: 28)) }
        let photo = MediaFile(name: "风景.jpg", width: 1200, height: 900)
        notes[4].blocks.append(DiaryBlock(kind: .photo, text: "在桥上", assets: [photo]))
        notes[14].blocks.append(DiaryBlock(kind: .drawing, assets: [MediaFile(name: "桥.png")]))
        let cache = DiaryComposer.TextHeights()
        func check(_ count: Int, width: CGFloat = 393, line: UInt = #line) {
            func targets(_ heights: DiaryComposer.TextHeights?) -> [DiaryComposer.MediaTarget] {
                DiaryComposer.mediaTargets(in: notes, width: width, viewportHeight: 852, scale: 3,
                    editing: true, yRange: 0...CGFloat.greatestFiniteMagnitude, heights: heights)
            }
            let warm = targets(cache)
            let cold = targets(nil)
            XCTAssertEqual(cache.measurements, count, line: line)
            XCTAssertEqual(warm.map { $0.file.id }, cold.map { $0.file.id }, line: line)
            XCTAssertEqual(warm.map { $0.pixels }, cold.map { $0.pixels }, line: line)
            XCTAssertEqual(warm.map { $0.minY...$0.maxY }, cold.map { $0.minY...$0.maxY }, line: line)
        }
        check(16)
        notes[1].city = "杭州"
        check(0)
        notes[0].blocks[0].text += "\n过桥以后"
        check(1)
        notes[7].blocks[0].styles = [TextRun(start: 0, length: 22, paragraph: .title, bold: true)]
        check(1)
        notes[4].blocks[1].text = String(repeating: "水面上的倒影", count: 10)
        check(1)
        notes.swapAt(0, 14)
        check(0)
        check(16, width: 320)
        defaults.set(JournalFace.song.rawValue, forKey: key)
        check(16, width: 320)
        let savedNotes = notes
        notes.removeAll()
        check(0, width: 320)
        notes = savedNotes
        check(16, width: 320)
    }

    @MainActor func testTwoHundredPhotosFirstScreenOnlyAndBoundedScrollCache() async throws {
        let originalBudget = DiaryImages.constrained
        defer {
            DiaryImages.setConstrained(originalBudget)
            DiaryImages.purgeAll()
        }
        DiaryImages.setConstrained(false)
        DiaryImages.purgeAll()
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root, access: VaultSession(SymmetricKey(size: .bits256)))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let sample = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 675), format: fmt).jpegData(withCompressionQuality: 0.75) { ctx in
            UIColor.systemGreen.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 675))
        }
        var photos: [MediaFile] = []
        for _ in 0..<200 {
            photos.append(try await DiaryImages.store(sample, in: store.media))
        }
        let rowsBefore = DiaryImages.rows(photos, width: 320)
        let block = DiaryBlock(kind: .photo, assets: photos)
        let insertion = DiaryComposer.insertionTargets(block, viewport: CGSize(width: 393, height: 852), scale: 3)
        XCTAssertEqual(insertion.first?.file, photos.first)
        XCTAssertEqual(insertion.last?.file, photos.last)
        XCTAssertLessThan(insertion.count, 40)
        XCTAssertFalse(insertion.contains { $0.file.id == photos[100].id })
        let spread = try XCTUnwrap(DiaryImages.rows(photos, width: 393 * (1 - 2 * 0.107)).first)
        let fitted = CGSize(width: spread.height * DiaryImages.ratio(photos[0]), height: spread.height)
        XCTAssertEqual(insertion.first?.pixels, DiaryImages.targetPixels(for: fitted, file: photos[0], scale: 3))

        try await Sample.write(store, [Passage(beganAt: Sample.midday, modifiedAt: Sample.midday,
                                               blocks: [block])],
                               at: Sample.midday, mode: .seal)
        let book = Notebook(store: store, locate: false)
        book.updateViewport(size: CGSize(width: 393, height: 852), scale: 3)
        try await book.read(Day(Sample.midday, zone: .gmt))

        let firstTargets = DiaryComposer.mediaTargets(in: book.visible, width: 393, viewportHeight: 852, scale: 3)
        XCTAssertLessThan(firstTargets.count, 25)
        for item in firstTargets where item.minY < 852 {
            XCTAssertNotNil(DiaryImages.cached(item.file, in: store.media, pixels: item.pixels))
        }
        XCTAssertNil(DiaryImages.cached(photos[190], in: store.media, pixels: firstTargets[0].pixels))

        // Use the live prediction window. Count each arrival once, including
        // reversals, independently of repeated SwiftUI body evaluations.
        let height: CGFloat = 852
        var pending = [UUID: Int]()
        var previous = Set<UUID>()
        var prepared = 0, unused = 0, hits = 0, arrivals = 0, peak = 0
        let all = DiaryComposer.mediaTargets(in: book.visible, width: 393, viewportHeight: height,
                                             scale: 3, yRange: 0...CGFloat.greatestFiniteMagnitude)
        let bottom = max(0, try XCTUnwrap(all.last).maxY - height)
        let offsets = Array(stride(from: CGFloat(0), to: bottom, by: 600)) + [bottom]
        XCTAssertFalse(DiaryImages.constrained)
        for (i, offset) in (offsets + offsets.reversed()).enumerated() {
            let velocity: CGFloat = i < offsets.count ? 3000 : -3000
            let range = ScrollLookahead.range(offsetY: offset, height: height, velocity: velocity,
                                               decodeTime: 0.035, limited: false)
            let window = all.filter { $0.maxY >= range.lowerBound && $0.minY <= range.upperBound }
            let screen = Set(window.filter { $0.maxY >= offset && $0.minY < offset + height }.map(\.file.id))
            DiaryImages.trim(keeping: screen)
            for item in window where !previous.contains(item.file.id) {
                let id = item.file.id
                let hot = DiaryImages.cached(item.file, in: store.media, pixels: item.pixels) != nil
                let visible = screen.contains(id)
                if visible {
                    arrivals += 1
                    if hot { hits += 1; pending[id] = nil }
                }
                if !hot {
                    unused += pending.removeValue(forKey: id) ?? 0
                    let image = try await DiaryImages.load(item.file, in: store.media, pixels: item.pixels,
                                                          priority: visible ? 3 : 2)
                    if !visible {
                        let cost = image.bytesPerRow * image.height
                        pending[id] = cost
                        prepared += cost
                    }
                }
                peak = max(peak, DiaryImages.cachedBytes)
                XCTAssertLessThanOrEqual(peak, 32 << 20)
            }
            previous = screen
        }
        unused += pending.values.reduce(0, +)
        print("[BENCH] 200图往返 就绪=\(hits)/\(arrivals) 预读=\(prepared)B 未用=\(unused)B 位图峰值=\(peak)B")
        XCTAssertGreaterThan(prepared, 0)
        XCTAssertEqual(hits, arrivals)
        XCTAssertLessThan(unused, prepared)
        let rowsAfter = DiaryImages.rows(photos, width: 320)
        XCTAssertEqual(rowsBefore.map(\.height), rowsAfter.map(\.height))

        book.pausePredictions(true)
        DiaryImages.setConstrained(true)
        DiaryImages.purgeAll()
        try await book.read(Day(Sample.midday, zone: .gmt))
        XCTAssertLessThanOrEqual(DiaryImages.cachedBytes, 12 << 20)
        for item in firstTargets {
            let hit = DiaryImages.cached(item.file, in: store.media, pixels: item.pixels) != nil
            XCTAssertEqual(hit, item.minY < 852)
        }
        XCTAssertTrue(firstTargets.contains { $0.minY >= 852 })
    }

    #if targetEnvironment(simulator)
    @MainActor func testEncryptedLongAudioStreamingSeekPauseAndTamperStop() async throws {
        try XCTSkipIf(AVAudioSession.sharedInstance().isOtherAudioPlaying, "避免打断其他音频。")
        let originalBudget = DiaryImages.constrained
        defer {
            ResourceLimits.shared.refresh(memoryPressure: false)
            DiaryImages.setConstrained(originalBudget)
        }
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = VaultSession(SymmetricKey(size: .bits256))
        let vault = MediaVault(directory: root, session: session)

        let clip = try Sample.recording(in: vault, segments: 24, bitRate: 128_000)
        let cipherSize = try FileFrames.regularSize(vault.url(for: clip))
        XCTAssertGreaterThan(cipherSize, UInt64(3 * FileFrames.chunk))

        let deck = DiaryPlayback()
        defer { deck.stop() }
        try await deck.toggle(clip, in: vault, fraction: 0.02)
        XCTAssertTrue(deck.playing)
        XCTAssertLessThanOrEqual(deck.cachedBufferBytes, 3 * FileFrames.chunk)
        let observer = Task { await deck.followPlayback() }
        defer { observer.cancel() }
        let legacyCopy = URL.temporaryDirectory.appending(path: "DiaryAudio").appending(path: clip.fileName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyCopy.path))

        // Cross-chunk seek to 78% and verify playback advances past 78%.
        for point in [0.32, 0.87, 0.06, 0.78] { deck.seek(to: point) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(1.5))
        while deck.playing && deck.progress <= 0.7802 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertGreaterThan(deck.progress, 0.78)
        XCTAssertLessThanOrEqual(deck.cachedBufferBytes, 3 * FileFrames.chunk)

        // Pause retains stream buffer; seeking while paused updates position without reopening; resume plays from new spot.
        deck.pause()
        await observer.value
        XCTAssertFalse(deck.playing)
        XCTAssertGreaterThan(deck.cachedBufferBytes, 0)
        deck.seek(to: 0.25)
        try await deck.toggle(clip, in: vault, fraction: deck.progress)
        XCTAssertTrue(deck.playing)
        XCTAssertEqual(deck.progress, 0.25, accuracy: 0.002)

        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        await Task.yield()
        XCTAssertTrue(deck.playing)
        XCTAssertLessThanOrEqual(deck.cachedBufferBytes, FileFrames.chunk)
        deck.pause()
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        await Task.yield()
        XCTAssertEqual(deck.cachedBufferBytes, 0)
        XCTAssertEqual(deck.fileID, clip.id)
        try await deck.toggle(clip, in: vault, fraction: deck.progress)
        XCTAssertTrue(deck.playing)

        // Tamper chunk 1 in the encrypted file and seek into chunk 1.
        let url = vault.url(for: clip)
        var corrupted = try Data(contentsOf: url)
        let tamperOffset = FileFrames.headerLength + FileFrames.chunk + FileFrames.overhead + 256
        corrupted[tamperOffset] ^= 0xFF
        try corrupted.write(to: url)
        deck.stop()
        XCTAssertEqual(deck.cachedBufferBytes, 0)

        // Seek directly into tampered chunk 1 (around 45% of the file): either throws immediately or stops with streamError.
        var rejectedCorruptedChunk = false
        do {
            try await deck.toggle(clip, in: vault, fraction: 0.45)
            let errDeadline = ContinuousClock.now.advanced(by: .seconds(1.5))
            while deck.playing && deck.failedFileID == nil && ContinuousClock.now < errDeadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            if !deck.playing && deck.failedFileID == clip.id {
                rejectedCorruptedChunk = true
            }
        } catch {
            rejectedCorruptedChunk = true
        }
        XCTAssertTrue(rejectedCorruptedChunk)
        XCTAssertFalse(deck.playing)
        XCTAssertNil(deck.fileID)
        XCTAssertEqual(deck.cachedBufferBytes, 0)
    }
    #endif
}
