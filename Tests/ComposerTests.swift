import AVFAudio
import UIKit
import XCTest
@testable import Diary

final class ComposerTests: XCTestCase {
    @MainActor func testSixInksKeepTheirStoredColourAcrossAppearances() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            for ink in InkTone.allCases {
                let body = NSMutableAttributedString(string: "晨光", attributes: JournalTypography().attributes)
                for color in [ink.color, ink.color.resolvedColor(with: traits)] {
                    body.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: body.length))
                    var block = DiaryBlock(text: body.string)
                    traits.performAsCurrent { block.rtf = JournalTypography.encoded(body) }
                    let saved = try NSAttributedString(data: XCTUnwrap(block.rtf),
                        options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
                    let actual = try XCTUnwrap(saved.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
                    XCTAssertTrue(actual.getRed(&r, green: &g, blue: &b, alpha: nil))
                    let expected = try XCTUnwrap(ink.storedColor.cgColor.components)
                    for (a, e) in zip([r, g, b], expected) { XCTAssertEqual(a, e, accuracy: 0.006) }
                    let reopened = JournalTypography.render(block).attributes(at: 0, effectiveRange: nil)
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
            if block.rtf == nil {
                _ = JournalTypography.format(.bold, in: text, selection: NSRange(location: 3, length: 2),
                                             style: JournalTypography())
            }
            XCTAssertTrue(JournalTypography(text.attributes(at: 3, effectiveRange: nil)).bold)
            block.rtf = try XCTUnwrap(JournalTypography.encoded(text))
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
                               cursor: InkCursor(), bodySize: size(block.text)) { _ in XCTFail("阅读不应写入") }
        let view = UITextView()
        let delegate = editor.makeCoordinator()
        for limit in [size(block.text), size(block.text, attachments: 1), size(block.text)] {
            editor.bodySize = limit
            delegate.update(editor, view: view)
            for index in [0, 3] {
                let attrs = view.textStorage.attributes(at: index, effectiveRange: nil)
                XCTAssertEqual(try XCTUnwrap(attrs[.font] as? UIFont).pointSize, limit, accuracy: 0.01)
                XCTAssertEqual(try XCTUnwrap(attrs[.paragraphStyle] as? NSParagraphStyle).firstLineHeadIndent,
                               limit * 2, accuracy: 0.01)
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
        let block = DiaryBlock(text: sample.string, rtf: rtf)
        let layout = DiaryComposer.pageLayout([Passage(blocks: [block])], editing: false)
        let read = JournalTypography.render(block, bodySize: layout.bodySize)
        for rich in [try XCTUnwrap(JournalTypography.richText(block)), read] {
            XCTAssertEqual((rich.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize, 22)
            XCTAssertEqual((rich.attribute(.font, at: 3, effectiveRange: nil) as? UIFont)?.pointSize, 16.5)
        }
    }

    @MainActor func testReadingSizeKeepsStoredEmphasisHeadingsAndManualSizes() throws {
        var body = JournalTypography()
        body.bold = true
        let rich = NSMutableAttributedString(string: "雨", attributes: body.attributes)
        body.size = 17 // One increment above the former default.
        rich.append(NSAttributedString(string: "风", attributes: body.attributes))
        body.apply(.paragraph(.title), reference: body)
        rich.append(NSAttributedString(string: "\n夜", attributes: body.attributes))
        let data = try XCTUnwrap(JournalTypography.encoded(rich))
        let saved = try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                           documentAttributes: nil)
        XCTAssertEqual((saved.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize, 15.5)
        let block = DiaryBlock(text: rich.string, rtf: data)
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
        let original = try XCTUnwrap(JournalTypography().attributes[.font] as? UIFont)
        let editor = InkEditor(block: DiaryBlock(), passageID: UUID(), editing: true,
                               requested: false, cursor: InkCursor()) { _ in }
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
        let block = DiaryBlock(text: text, rtf: try XCTUnwrap(JournalTypography.encoded(view.textStorage)))
        let reader = InkEditor(block: block, passageID: editor.passageID, editing: false,
                               requested: false, cursor: InkCursor()) { _ in }
        let reopened = UITextView()
        let delegate = reader.makeCoordinator()
        delegate.update(reader, view: reopened)
        try check(reopened.textStorage, bold: true)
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
        text.rtf = try XCTUnwrap(JournalTypography.encoded(rich))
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

    #if targetEnvironment(simulator)
    // The signal is only decoded offline. Playback uses a separate all-zero recording.
    private func aacFixture(in vault: MediaVault, silent: Bool) throws -> MediaFile {
        let temp = try vault.temporaryURL(extension: "m4a")
        defer {
            if FileManager.default.fileExists(atPath: temp.path) { vault.discardTemporary(temp) }
        }
        let rate = 44_100
        let writer = try AVAudioFile(forWriting: temp, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000
        ])
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: AVAudioFrameCount(rate)))
        pcm.frameLength = pcm.frameCapacity
        let samples = try XCTUnwrap(pcm.floatChannelData?[0])
        for second in 0..<4 {
            for i in 0..<rate {
                samples[i] = silent || second == 0 ? 0 : 0.5 * sin(2 * .pi * 440 * Float(i) / Float(rate))
            }
            try writer.write(from: pcm)
        }
        writer.close()
        var clip = MediaFile(name: "合成.m4a")
        try vault.commitTemporary(temp, as: clip)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))

        let reader = try AVAudioFile(forReading: vault.url(for: clip))
        XCTAssertEqual(reader.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatMPEG4AAC)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: AVAudioFrameCount(rate / 10)))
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

    func testAACDecodeAndMetering() throws {
        let vault = MediaVault(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let clip = try aacFixture(in: vault, silent: false)
        XCTAssertEqual(clip.duration, 4, accuracy: 0.08)
        XCTAssertGreaterThanOrEqual(clip.waveform.count, 39)
        XCTAssertTrue(clip.waveform.prefix(6).allSatisfy { $0 < 0.02 })
        XCTAssertGreaterThan(try XCTUnwrap(clip.waveform.dropFirst(15).max()), 0.85)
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
            try deck.toggle(clip, in: vault, fraction: 0.10)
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
            try deck.toggle(clip, in: vault, fraction: deck.progress)
            await observer.value
            XCTAssertFalse(deck.playing)
            XCTAssertEqual(deck.fileID, clip.id)
            XCTAssertGreaterThan(deck.progress, 0.55)
            deck.seek(to: 0.35)
            try deck.toggle(clip, in: vault, fraction: deck.progress)
            XCTAssertTrue(deck.playing)
            XCTAssertEqual(deck.progress, 0.35, accuracy: 0.001)
            deck.pause()
            let saved = deck.progress
            XCTAssertFalse(deck.playing)
            XCTAssertEqual(deck.fileID, clip.id)
            deck.pause()
            XCTAssertEqual(deck.progress, saved)
            try deck.toggle(clip, in: vault, fraction: saved)
            XCTAssertEqual(deck.progress, saved, accuracy: 0.001)
            deck.stop()
            XCTAssertFalse(deck.playing)
            XCTAssertNil(deck.fileID)
            XCTAssertEqual(deck.progress, 0)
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
        let editor = InkEditor(block: saved, passageID: UUID(), editing: true, requested: false, cursor: cursor) { saved = $0 }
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
        XCTAssertNotNil(saved.rtf)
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
                               cursor: InkCursor()) { saved = $0 }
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
        let updated = DiaryBlock(text: block.text, rtf: JournalTypography.encoded(rich))
        let read = JournalTypography.render(updated)
        for i in [0, 2] {
            let run = JournalTypography(read.attributes(at: i, effectiveRange: nil))
            XCTAssertFalse(run.indented)
            XCTAssertEqual(run.paragraph, .body)
            XCTAssertEqual(run.bold, i == 0)
        }
    }

    @MainActor func testChineseMarkedTextWaitsForCandidateAndKeepsParagraphIndent() {
        let cursor = InkCursor()
        var saved = [DiaryBlock]()
        let editor = InkEditor(block: DiaryBlock(), passageID: UUID(), editing: true,
                               requested: false, cursor: cursor) { saved.append($0) }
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
    }

    @MainActor func testEditorCoordinatorCanBeReleasedAfterFocusing() async {
        weak var prior: InkCoordinator?
        weak var priorCursor: InkCursor?
        autoreleasepool {
            let cursor = InkCursor()
            let input = InkEditor(block: DiaryBlock(), passageID: UUID(), editing: true,
                                  requested: false, cursor: cursor) { _ in }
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
}
