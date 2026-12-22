import AVFAudio
import CryptoKit
import UIKit
import XCTest
@testable import Diary

#if targetEnvironment(simulator)
extension Sample {
    static func recording(in vault: MediaVault, segments: Int, bitRate: Int) throws -> MediaFile {
        let temp = try vault.temporaryURL(extension: "m4a")
        defer {
            if FileManager.default.fileExists(atPath: temp.path) { vault.discardTemporary(temp) }
        }
        let rate = 44_100
        let writer = try AVAudioFile(forWriting: temp, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: bitRate
        ])
        let chunkFrames = AVAudioFrameCount(rate * 10)
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: chunkFrames))
        pcm.frameLength = chunkFrames
        if let ch = pcm.floatChannelData?[0] {
            // Broadband low-amplitude signal prevents AAC silence compression so size reflects bitrate.
            var state: UInt32 = 0x1234_5678
            for i in 0..<Int(chunkFrames) {
                state = state &* 1_664_525 &+ 1_013_904_223
                ch[i] = (Float(state >> 16) / 32_768.0 - 1.0) * 0.05
            }
        }
        var totalSeconds = 0.0
        for _ in 0..<segments {
            try writer.write(from: pcm)
            totalSeconds += 10.0
        }
        writer.close()
        let file = MediaFile(name: "长录音.m4a", duration: totalSeconds, waveform: Array(repeating: 0.1, count: 64))
        try vault.commitTemporary(temp, as: file)
        return file
    }
}
#endif

@MainActor
final class PerformanceTests: XCTestCase {
    private func makePhotoPayload(width: Int = 900, height: Int = 675, seed: Int) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).jpegData(withCompressionQuality: 0.75) { ctx in
            let hue = CGFloat((seed * 37) % 360) / 360.0
            UIColor(hue: hue, saturation: 0.45, brightness: 0.82, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: (seed * 19) % max(1, width - 80), y: (seed * 23) % max(1, height - 80), width: 64, height: 64))
        }
        return data
    }

    func testLongDraftAndRichTextCosts() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root, key: .init(size: .bits256))
        let day = Day(Sample.midday, zone: .gmt)
        let text = String(repeating: "午后下起小雨，天黑前又放晴了。", count: 130)
        let emphasis = stride(from: 0, to: text.utf16.count - 10, by: 100).map {
            TextRun(start: $0, length: 10, size: 19, bold: true)
        }
        let rich = JournalTypography.render(DiaryBlock(text: text, styles: emphasis))
        var note = Sample.note(text)
        let start = ContinuousClock.now
        for _ in 0..<20 { note.blocks[0].styles = try XCTUnwrap(JournalTypography.styles(rich)) }
        let encoded = ContinuousClock.now
        let bytes = try JSONEncoder().encode(note.blocks[0]).count
        XCTAssertEqual(note.blocks[0].styles, emphasis)
        XCTAssertLessThan(bytes, text.utf8.count + 2048)
        print("[BENCH] 原文字节=\(text.utf8.count) 文字块JSON字节=\(bytes)")
        var entry = JournalEntry(day: day, passages: (0..<15).map { _ in Sample.note(text) } + [note])
        let writing = ContinuousClock.now
        for _ in 0..<20 {
            entry.passages[15].blocks[0].text += "风"
            try db.put(entry, draft: true)
        }
        let saved = ContinuousClock.now
        XCTAssertEqual(db.reusedPassages, 15)
        XCTAssertEqual(try db.entry(day), entry)
        try db.finishIndex(entry)
        let indexed = ContinuousClock.now
        print("[BENCH] 加密库 journal=\(try db.journalMode()) 富文本编码=\((encoded - start) / 20) " +
              "16段草稿=\((saved - writing) / 20) 完成索引=\(indexed - saved)")
        XCTAssertEqual(try db.matches("小雨").first?.id, day)
    }

    func testDigitFontsDoNotMultiplyAuthoredStyles() throws {
        let text = String(repeating: "今天早上跑了5公里，沿路有许多梧桐树。啊", count: 1000)
        let emphasis = [TextRun(start: 4, length: 8, tone: .gold, bold: true)]
        let block = DiaryBlock(text: text, styles: emphasis)
        let editor = InkEditor(block: block, passageID: UUID(), editing: true,
                               requested: false, cursor: InkCursor()) { _, _ in }
        let coordinator = editor.makeCoordinator()
        let view = InkTextView()
        coordinator.update(editor, view: view)
        let storage = view.textStorage
        let full = NSRange(location: 0, length: storage.length)
        var fonts = 0, styles = 0
        storage.enumerateAttribute(.font, in: full) { _, _, _ in fonts += 1 }
        JournalTypography.enumerateStyles(in: storage, range: full) { _, _ in styles += 1 }
        XCTAssertGreaterThanOrEqual(fonts, 2_000)
        XCTAssertEqual(styles, 3)
        var times = [Duration]()
        for i in 0..<25 {
            storage.replaceCharacters(in: NSRange(location: storage.length - 1, length: 1), with: i.isMultiple(of: 2) ? "风" : "雨")
            let start = ContinuousClock.now
            let result = JournalTypography.styles(storage)
            times.append(ContinuousClock.now - start)
            XCTAssertEqual(result, emphasis)
        }
        print("[BENCH] \(full.length)字 \(fonts)段字体 \(styles)段样式 提取中位数=\(times.sorted()[12])")
    }

    func testMixedSearchFiltersBeforeCopyingTenYearsOfText() throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try JournalDatabase(folder: root, key: .init(size: .bits256))
        let paragraph = String(repeating: "四点半又下过一次雨，晾的衬衫还得明天再收。记得的是街角那把伞。\n", count: 64)
        let terms = ["B站", "2026年", "iPhone拍照", "MacBook合盖", "3月", "5公里", "Café馆", "！？", "😊", "京都"]
        let oldest = Day(Sample.midday - 3649 * 86_400, zone: .gmt)
        try db.transaction {
            for i in 0..<3650 {
                let date = Sample.midday - Double(i) * 86_400
                let extra = i == 3649 ? " 在B站看了iPhone拍照，2026年3月跑了5公里。MacBook合盖。Cafe馆。京都！？😊" : ""
                var entry = JournalEntry(day: Day(date, zone: .gmt), passages: [Sample.note("① 温度 23℃ 20°C · ￥5 ¥2 × → " + paragraph + extra, at: date)])
                entry.seal(at: date + 172_800, automatic: true)
                try db.put(entry)
            }
        }
        for word in terms {
            let filter = JournalQuery(word).statement(media: .all, dates: nil, missing: "0")
            XCTAssertEqual(try db.query(filter.sql, parameters: filter.values), 1, word)
            var times = [Duration]()
            for _ in 0..<3 {
                let start = ContinuousClock.now
                let hits = try db.matches(word)
                times.append(ContinuousClock.now - start)
                XCTAssertEqual(hits.map(\.id), [oldest])
            }
            print("[BENCH] 加锁混排 3650×\(paragraph.count) \(word) 中位数=\(times.sorted()[1])")
        }
    }

    func testTenYearStartupAndSearch() async throws {
        for locked in [false, true] {
            let root = Sample.root()
            defer { try? FileManager.default.removeItem(at: root) }
            let count = 3_650
            let key: SymmetricKey? = locked ? SymmetricKey(size: .bits256) : nil
            let access = VaultSession(key)
            let image = MediaFile(name: "雨后.jpg")
            let second = MediaFile(name: "屋檐.jpg")
            let media = MediaVault(directory: root.appendingPathComponent("Media", isDirectory: true), session: access)
            try media.save(Data([1, 2, 3]), as: image)
            try media.save(Data([4, 5]), as: second)
            let paragraph = String(repeating: "四点半又下过一次雨，晾的衬衫还得明天再收。记得的是街角那把伞。\n", count: 64)
            do {
                let database = try JournalDatabase(folder: root, key: key)
                try database.transaction {
                    for i in 0..<count {
                        let time = Sample.midday - Double(i) * 86_400
                        var note = Sample.note(paragraph, at: time)
                        if i % 10 == 0 { note.city = "杭州"; note.place = "河畔小店" }
                        if i % 100 == 0 || i == count - 1 {
                            note.blocks.append(DiaryBlock(kind: .photo, text: i == count - 1 ? "屋檐" : "", assets: [image, second]))
                        }
                        var entry = JournalEntry(day: Day(time, zone: .gmt), passages: [note])
                        entry.seal(at: time + 172_800, automatic: true)
                        if i == 10 { entry.late = [Sample.note("Café19 再记", at: time + 173_000)] }
                        try database.put(entry)
                    }
                }
            }

            let start = ContinuousClock.now
            let store = try JournalStore(folder: root, access: access)
            let book = Notebook(store: store, locate: false)
            try await book.load()
            let loaded = ContinuousClock.now
            let timeline = SkyTimeline(days: book.days)
            XCTAssertEqual(timeline.entries.count, count)
            XCTAssertEqual(book.focus, Day(Sample.midday, zone: .gmt))

            let search = ContinuousClock.now
            let none = try await store.matches("次的")
            let scanned = ContinuousClock.now
            let first = try await store.matches("一次", limit: 24)
            let painted = ContinuousClock.now
            let hits = try await store.matches("一次")
            let done = ContinuousClock.now
            let mode = locked ? "加锁" : "未锁"
            print("[BENCH] 3650天(\(mode)) 加载=\(loaded - start) 未命中=\(scanned - search) 首批24条=\(painted - scanned) 全命中=\(done - painted)")
            XCTAssertTrue(none.isEmpty)
            XCTAssertEqual(first.map(\.id), Array(book.days.prefix(24)))
            XCTAssertEqual(hits.map(\.id), book.days)
            let filters = ContinuousClock.now
            let photos = try await store.matches("", media: .photo)
            let mediaFound = ContinuousClock.now
            let located = try await store.matches("河畔", media: .photo)
            let bothFound = ContinuousClock.now
            let city = try await store.matches("杭州", limit: 24)
            print("[BENCH] 3650天(\(mode)) 仅照片=\(mediaFound - filters) 地点与照片=\(bothFound - mediaFound) 城市首批=\(ContinuousClock.now - bothFound)")
            XCTAssertEqual(photos.count, 38)
            XCTAssertEqual(located.map(\.id), Array(photos.dropLast()).map(\.id))
            XCTAssertEqual(city.count, 24)
            for word in ["的是", "次的", "cafe19", "洗脚"] {
                let start = ContinuousClock.now
                let rows = try await store.matches(word)
                print("[BENCH] 3650天×\(paragraph.count)字(\(mode)) \(word)=\(ContinuousClock.now - start)")
                XCTAssertEqual(rows.count, word == "的是" ? count : (word == "cafe19" ? 1 : 0))
                if word == "cafe19" { XCTAssertEqual(rows.first?.late, true) }
            }
            let captions = try await store.matches("屋檐")
            XCTAssertEqual(captions.map(\.id), Array(book.days.suffix(1)))
            XCTAssertEqual(try store.media.load(image), Data([1, 2, 3]))
            // Repeat the panel's debounce and first delivery. Rendering is
            // sampled separately. Do not make the host's speed a CI assertion.
            var latencies = [Duration]()
            let terms = ["一次", "次的", "的是", "cafe19", "屋檐", "洗脚"]
            for _ in 0..<4 {
                for term in terms {
                    let began = ContinuousClock.now
                    try await Task.sleep(for: .milliseconds(45))
                    var first: [Match]?
                    for try await rows in store.searchResults(term) {
                        first = rows
                        break
                    }
                    latencies.append(ContinuousClock.now - began)
                    let expected = ["一次": 24, "的是": 24, "屋檐": 1, "cafe19": 1]
                    XCTAssertEqual(first?.count, expected[term] ?? 0, term)
                }
            }
            let p95 = latencies.sorted()[Int(ceil(Double(latencies.count) * 0.95)) - 1]
            print("[BENCH] 3650天(\(mode)) \(latencies.count)次含防抖首批 p95=\(p95)")
            let span = book.days[364]...book.days[0]
            try await measureCombinedSearch(store, folder: root, mode: mode, span: span)
            let cancelled = Task { try await store.matches("没有这个词 雨 -雪", dates: span) }
            cancelled.cancel()
            do { _ = try await cancelled.value; XCTFail("取消的查询不应交付结果") }
            catch is CancellationError {}
            let after = try await store.matches("一次", limit: 1)
            XCTAssertEqual(after.first?.id, book.days.first)
            #if targetEnvironment(simulator)
            if locked {
                let destination = try JournalStore(folder: root.appending(path: "恢复"), access: VaultSession(.init(size: .bits256)))
                let startBytes = Self.footprint()
                let monitor = Self.monitorFootprint(from: startBytes)
                defer { monitor.cancel() }
                let archive = try await store.backup(password: "往日")
                defer { archive.discard() }
                let progress = Progress(totalUnitCount: -1)
                let report = try await destination.restore(archive.file, password: "往日", progress: progress)
                monitor.cancel()
                let peak = await monitor.value
                print("[BENCH] 3650天加密备份及恢复 文件=\(try FileFrames.regularSize(archive.file))B 进程起点=\(startBytes)B 峰值=\(peak)B")
                XCTAssertTrue(progress.isFinished)
                XCTAssertEqual(report.added, count)
                let restored = try await destination.days()
                let oldest = try await destination.entry(try XCTUnwrap(restored.last))
                let late = try await destination.matches("cafe19")
                XCTAssertEqual(restored, book.days)
                XCTAssertEqual(oldest?.passages.first?.blocks.first?.text, paragraph)
                XCTAssertNotNil(oldest?.sealedAt)
                XCTAssertEqual(late.first?.late, true)
                XCTAssertEqual(try destination.media.load(second), Data([4, 5]))
                try await measureChecks("3650天", store: store, archive: archive.file, days: count, files: 2)
            }
            #endif
        }
    }

    private func measureCombinedSearch(_ store: JournalStore, folder: URL, mode: String, span: ClosedRange<Day>) async throws {
        let file = folder.appending(path: "Journal.sqlite")
        let before = try FileFrames.regularSize(file)
        #if targetEnvironment(simulator)
        let initial = Self.footprint()
        let sampling = Self.monitorFootprint(from: initial)
        defer { sampling.cancel() }
        #endif
        let cases: [(String, ClosedRange<Day>?, Int)] = [
            ("杭州 雨", nil, 365), ("杭州 雨", span, 37), ("一次 杭州 -cafe19", nil, 364),
            ("次的 雨", nil, 0), ("次的 雨", span, 0), ("一次 -雪", nil, 3650), ("", span, 365), ("-雨", nil, 0)
        ]
        var firsts = [Duration]()
        for trial in 0..<3 {
            for (input, dates, expected) in cases {
                let began = ContinuousClock.now
                if !input.isEmpty { try await Task.sleep(for: .milliseconds(45)) }
                let started = ContinuousClock.now
                var prefix: [Day]?
                for try await batch in store.searchResults(input, dates: dates) {
                    if let prefix {
                        XCTAssertEqual(Array(batch.prefix(prefix.count)).map(\.id), prefix)
                    } else {
                        firsts.append(ContinuousClock.now - began)
                        if trial == 0 {
                            print("[BENCH] 3650天(\(mode)) \(input) \(dates == nil ? "全期" : "365天") 查询首批=\(ContinuousClock.now - started)")
                        }
                    }
                    prefix = batch.map(\.id)
                }
                XCTAssertEqual(prefix?.count, expected, input)
            }
        }
        let p95 = firsts.sorted()[Int(ceil(Double(firsts.count) * 0.95)) - 1]
        print("[BENCH] 3650天(\(mode)) \(firsts.count)次组合含防抖首批 p95=\(p95)")
        #if targetEnvironment(simulator)
        sampling.cancel()
        print("[BENCH] 3650天(\(mode)) 组合检索采样峰值增量=\(await sampling.value - initial)B")
        #endif
        XCTAssertEqual(try FileFrames.regularSize(file), before)
    }

    private nonisolated static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? info.phys_footprint : 0
    }

    private nonisolated static func monitorFootprint(from start: UInt64) -> Task<UInt64, Never> {
        Task<UInt64, Never>.detached { @Sendable [start] in
            var peak = start
            repeat {
                peak = max(peak, PerformanceTests.footprint())
                try? await Task.sleep(for: .milliseconds(4))
            } while !Task.isCancelled
            return peak
        }
    }

    func testSkyColdLoadReuseAndAdvanceByTheme() async throws {
        for theme in SkyTheme.allCases {
            SkyCache.trim(background: true)
            let initial = Self.footprint()
            let monitor = Self.monitorFootprint(from: initial)
            defer { monitor.cancel(); SkyCache.trim(background: true) }
            let cpu = clock()
            let start = ContinuousClock.now
            let loaded = await SkyCache.load(theme)
            let cold = ContinuousClock.now
            let cached = await SkyCache.load(theme)
            let warm = ContinuousClock.now
            let next = await SkyCache.load(theme, at: 0.22, advance: true)
            let end = ContinuousClock.now
            let cpuMS = 1_000 * Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
            let art = try XCTUnwrap(loaded)
            XCTAssertTrue(cached === art)
            let advanced = try XCTUnwrap(next)
            XCTAssertNotEqual(art.field.firstRow, advanced.field.firstRow)
            XCTAssertEqual(art.field.image.width, advanced.field.image.width)
            XCTAssertTrue(SkyCache.ready(theme) === art, "预绘不能替换当前画面")
            let cost = art.sharedCost + art.themeCost
            monitor.cancel()
            let peak = await monitor.value
            print("[BENCH] \(theme.rawValue) 首绘=\(cold - start) 命中=\(warm - cold) " +
                  "前移=\(end - warm) CPU=\(cpuMS)ms 单景缓存估算=\(cost)B 进程起点=\(initial)B 峰值=\(peak)B")
        }
    }

    #if targetEnvironment(simulator)
    private func measureChecks(_ sample: String, store: JournalStore, archive: URL, days: Int, files: Int) async throws {
        for local in [false, true] {
            let usage = try await store.storageUsage()
            let progress = Progress(totalUnitCount: -1)
            let initial = Self.footprint()
            let monitor = Self.monitorFootprint(from: initial)
            defer { monitor.cancel() }
            let start = ContinuousClock.now
            if local {
                let result = try await store.checkLibrary(progress: progress)
                XCTAssertEqual(result, LibraryCheck(days: days, originals: files))
            } else {
                let result = try await store.verifyBackup(archive, password: "往日", progress: progress)
                XCTAssertEqual(result, BackupSummary(days: days, attachments: files))
            }
            let elapsed = ContinuousClock.now - start
            monitor.cancel()
            let delta = await monitor.value - initial
            print("[BENCH] \(sample) \(local ? "本机检查" : "只读验证") 耗时=\(elapsed) 进程峰值增量=\(delta)B")
            XCTAssertTrue(progress.isFinished)
            let after = try await store.storageUsage()
            XCTAssertEqual(after, usage)
        }
    }

    func testLargeOriginalVerificationAndInspection() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JournalStore(folder: root, access: VaultSession(.init(size: .bits256)))
        let audio = MediaFile(name: "样本.m4a")
        let size = UInt64(64 * FileFrames.chunk + 13)
        let original = store.media.url(for: audio)
        try store.media.write(original, size: size) { Data(repeating: 0x27, count: $0) }
        var passage = Sample.note("合成字节，验证流程无需解码媒体")
        passage.blocks.append(DiaryBlock(kind: .audio, assets: [audio]))
        try await Sample.write(store, [passage])
        let archive = try await store.backup(password: "往日")
        defer { archive.discard() }
        try await measureChecks("64MiB附件", store: store, archive: archive.file, days: 1, files: 1)
        XCTAssertEqual(try FileFrames.regularSize(original), try FileFrames.encryptedSize(size))
    }

    func testOverlappingPhotoAndPanoramaDetails() async throws {
        let limited = DiaryImages.constrained
        DiaryImages.setConstrained(false)
        defer { DiaryImages.setConstrained(limited) }
        for (width, height, locked) in [(8064, 6048, true), (16384, 3800, false)] {
            let root = Sample.root()
            defer { try? FileManager.default.removeItem(at: root) }
            let vault = MediaVault(directory: root, session: VaultSession(locked ? SymmetricKey(size: .bits256) : nil))
            let jpeg = try autoreleasepool { try makePhotoPayload(width: width, height: height, seed: 4) }
            let file = try await DiaryImages.store(jpeg, in: vault)
            let left = CGRect(x: 0.05, y: 0.1, width: 0.25, height: 0.5)
            let right = CGRect(x: 0.55, y: 0.1, width: 0.25, height: 0.5)
            let start = Self.footprint()
            let monitor = Self.monitorFootprint(from: start)
            defer { monitor.cancel() }
            let begin = ContinuousClock.now
            async let a = DiaryImages.loadRegion(file, in: vault, normalizedRect: left, maxPixels: 4096)
            async let b = DiaryImages.loadRegion(file, in: vault, normalizedRect: right, maxPixels: 4096)
            let pair = try await (a, b)
            let elapsed = ContinuousClock.now - begin
            monitor.cancel()
            let peak = await monitor.value
            for image in [pair.0, pair.1] {
                XCTAssertEqual(image.width, width / 4)
                XCTAssertEqual(image.height, height / 2)
            }
            XCTAssertEqual(try vault.load(file), jpeg)
            print("[BENCH] 同时请求两处 \(width)×\(height) 加锁=\(locked) 总计=\(elapsed) 起点=\(start)B 进程峰值=\(peak)B")
        }
    }

    func testEncrypted48MPPhotoPreviewAndDetail() async throws {
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = MediaVault(directory: root, session: VaultSession(SymmetricKey(size: .bits256)))
        // Discard the fixture drawing context before sampling. Report the
        // whole simulator test process, not a guess from the returned tile.
        let jpeg = try autoreleasepool { try makePhotoPayload(width: 8000, height: 6000, seed: 1) }
        let file = try await DiaryImages.store(jpeg, in: vault)
        XCTAssertEqual(file.width * file.height, 48_000_000)
        let start = Self.footprint()
        let monitor = Self.monitorFootprint(from: start)
        defer { monitor.cancel() }
        let began = ContinuousClock.now
        let image = try await DiaryImages.load(file, in: vault, pixels: 1170, priority: 3, cacheResult: false)
        let preview = ContinuousClock.now
        XCTAssertEqual(image.width, 1170, accuracy: 1)
        let region = try await DiaryImages.loadRegion(file, in: vault,
            normalizedRect: CGRect(x: 0.05, y: 0.1, width: 0.20, height: 0.20), maxPixels: 1600)
        let ready = ContinuousClock.now
        XCTAssertEqual(region.width, 1600, accuracy: 1)
        XCTAssertEqual(region.height, 1200, accuracy: 1)
        monitor.cancel()
        let peak = await monitor.value
        print("[BENCH] 4800万像素加锁 JPEG 预览=\(preview - began) 局部=\(ready - preview) 进程起点=\(start)B 峰值=\(peak)B")
        XCTAssertEqual(try vault.load(file), jpeg)
    }
    #endif

    func testMultiPhoto200AndPageTurnBaseline() async throws {
        for locked in [false, true] {
            let root = Sample.root()
            defer { try? FileManager.default.removeItem(at: root) }
            let access = VaultSession(locked ? SymmetricKey(size: .bits256) : nil)
            let store = try JournalStore(folder: root, access: access)
            let basePayloads = try (0..<4).map { try makePhotoPayload(seed: $0) }
            var photos200: [MediaFile] = []
            for i in 0..<200 {
                let stored = try await DiaryImages.store(basePayloads[i % basePayloads.count], in: store.media)
                photos200.append(stored)
            }
            var neighborPhotos: [MediaFile] = []
            for i in 0..<9 {
                let stored = try await DiaryImages.store(basePayloads[i % basePayloads.count], in: store.media)
                neighborPhotos.append(stored)
            }
            let day1 = Sample.midday
            let day2 = Sample.midday - 86_400
            try await Sample.write(store, [Passage(beganAt: day1, modifiedAt: day1, blocks: [
                DiaryBlock(text: "二百张图样本。"), DiaryBlock(kind: .photo, assets: photos200)
            ])], at: day1, mode: .seal)
            try await Sample.write(store, [Passage(beganAt: day2, modifiedAt: day2, blocks: [
                DiaryBlock(text: "相邻多图样本。"), DiaryBlock(kind: .photo, assets: neighborPhotos)
            ])], at: day2, mode: .seal)

            let fontStart = ContinuousClock.now
            await JournalFace.prepare([.current])
            let openStart = ContinuousClock.now
            let book = Notebook(store: store, locate: false)
            book.updateViewport(size: CGSize(width: 393, height: 852), scale: 3)
            try await book.load()
            try await book.read(Day(day1, zone: .gmt))
            let firstReady = ContinuousClock.now
            let targets = DiaryComposer.mediaTargets(in: book.visible, width: 393, viewportHeight: 852, scale: 3)
            var firstScreenBytes = 0
            for item in targets {
                let cg = try await DiaryImages.load(item.file, in: store.media, pixels: item.pixels)
                firstScreenBytes += cg.bytesPerRow * cg.height
            }
            let openDone = ContinuousClock.now

            let turnStart = ContinuousClock.now
            try await book.step(older: true)
            let neighborTargets = DiaryComposer.mediaTargets(in: book.visible, width: 393, viewportHeight: 852, scale: 3)
            var neighborBytes = 0
            for item in neighborTargets {
                let cg = try await DiaryImages.load(item.file, in: store.media, pixels: item.pixels)
                neighborBytes += cg.bytesPerRow * cg.height
            }
            let turnDone = ContinuousClock.now
            let mode = locked ? "加锁" : "未锁"
            print("[BENCH] 200图(\(mode)) 字体=\(openStart - fontStart) 交接(\(targets.filter { $0.minY < 852 }.count)图)=\(firstReady - openStart) 邻近补图=\(openDone - firstReady)")
            print("[BENCH] 200图(\(mode)) 首屏及半屏(\(targets.count)图)=\(openDone - openStart) 位图=\(firstScreenBytes)B 翻篇邻页=\(turnDone - turnStart) 位图=\(neighborBytes)B")
            XCTAssertEqual(DiaryImages.rows(photos200, width: 320).flatMap(\.photos).count, 200)
            DiaryImages.purgeAll()
        }
    }

    #if targetEnvironment(simulator)
    func testEncryptedMultiChunkAudioBaseline() async throws {
        try XCTSkipIf(AVAudioSession.sharedInstance().isOtherAudioPlaying, "避免打断其他音频。")
        let root = Sample.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = MediaVault(directory: root, session: VaultSession(SymmetricKey(size: .bits256)))
        let clip = try Sample.recording(in: vault, segments: 180, bitRate: 96_000)
        let cipherSize = try FileFrames.regularSize(vault.url(for: clip))
        XCTAssertGreaterThan(cipherSize, UInt64(16 * FileFrames.chunk))

        let deck = DiaryPlayback()
        defer { deck.stop() }
        let footprint = Self.footprint()
        let monitor = Self.monitorFootprint(from: footprint)
        defer { monitor.cancel() }
        let start = ContinuousClock.now
        try await deck.toggle(clip, in: vault, fraction: 0.05)
        let started = ContinuousClock.now
        XCTAssertTrue(deck.playing)
        let streamBuffer = deck.cachedBufferBytes
        XCTAssertLessThanOrEqual(streamBuffer, 3 * FileFrames.chunk)
        let following = Task { await deck.followPlayback() }
        defer { following.cancel() }
        let sought = ContinuousClock.now
        deck.seek(to: 0.94)
        let deadline = ContinuousClock.now + .seconds(2)
        while deck.playing, deck.progress < 0.94 + 0.1 / clip.duration, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let playing = ContinuousClock.now
        XCTAssertTrue(deck.playing)
        XCTAssertGreaterThan(deck.progress, 0.94 + 0.09 / clip.duration)
        XCTAssertLessThanOrEqual(deck.cachedBufferBytes, 3 * FileFrames.chunk)
        monitor.cancel()
        let peak = await monitor.value
        print("[BENCH] 加密录音\(clip.duration)秒 \(cipherSize)B 首播=\(started - start) 拖播至前进0.1秒=\(playing - sought) " +
              "首播缓冲=\(streamBuffer)B 进程起点=\(footprint)B 峰值=\(peak)B")
    }
    #endif

    func testDustReusesOnlyReleasedSurfacesAndClearsOldLight() throws {
        let pool = DustBuffers()
        var retained: CGImage?
        try autoreleasepool {
            retained = try XCTUnwrap(SkyTexture(width: 90, height: 80, dust: pool) { $0[0] = 77 }).image
            _ = try XCTUnwrap(SkyTexture(width: 90, height: 80, dust: pool) { $0[0] = 139 })
        }
        let next = try XCTUnwrap(SkyTexture(width: 90, height: 80, dust: pool) {
            XCTAssertEqual($0[0], 0)
            $0[0] = 21
        })
        XCTAssertGreaterThan(pool.reused, 0)
        let original = try XCTUnwrap(retained?.dataProvider?.data) as Data
        let current = try XCTUnwrap(next.image.dataProvider?.data) as Data
        XCTAssertEqual(original.first, 77)
        XCTAssertEqual(current.first, 21)
    }

    func testVisibleSkyEntryCostsByTheme() async throws {
        // Compare actual day pixels, including the rim even when it is hidden.
        func lights(_ renderer: SkyRenderer) -> [SHA256.Digest] {
            renderer.layer.sublayers?.flatMap { day -> [SHA256.Digest] in
                let parts = day.sublayers ?? []
                guard parts.contains(where: { $0.name == "sky.rim" }) else { return [] }
                return parts.compactMap { part in
                    guard !part.isHidden || part.name == "sky.rim",
                          let image = part.contents as! CGImage?, let data = image.dataProvider?.data else { return nil }
                    return SHA256.hash(data: data as Data)
                }
            } ?? []
        }

        let seed: UInt64 = 0x517c_c1b7_2722_0a95
        let dates = (0..<24).map { Sample.midday - Double($0) * 86_400 }
        let timeline = SkyTimeline(dates, calendar: Calendar(identifier: .gregorian), seed: seed)
        let scroll = (0..<100).map { timeline.last * CGFloat($0) / 100 }.max {
            timeline.visible(at: $0).count < timeline.visible(at: $1).count
        } ?? 0
        for theme in SkyTheme.allCases {
            let art = try XCTUnwrap(SkyArt(theme: theme, seed: seed, at: scroll - timeline.last))
            let renderer = SkyRenderer(art: art)
            var cold = [Duration](), warm = [Duration]()
            var reference = [Int: CGPoint]()
            var pixels = [SHA256.Digest]()
            for iteration in 0..<10 {
                renderer.clearDays()
                let ahead = !iteration.isMultiple(of: 2)
                if ahead {
                    renderer.prepareDays(timeline, at: scroll)
                    await renderer.preparation?.value
                }
                var frame = SkyFrame(size: CGSize(width: 393, height: 852), time: 0.5, timeline: timeline,
                                     scroll: scroll, level: .home, zoom: 2, focus: 0, swipe: 0)
                let start = ContinuousClock.now
                renderer.locate(&frame)
                _ = renderer.draw(frame)
                let duration = ContinuousClock.now - start
                if ahead { warm.append(duration) } else { cold.append(duration) }
                if iteration == 0 {
                    reference = frame.landings
                    pixels = lights(renderer)
                }
                XCTAssertEqual(reference, frame.landings)
                XCTAssertEqual(pixels, lights(renderer), theme.rawValue)
            }
            XCTAssertEqual(reference.count, 7)
            XCTAssertFalse(pixels.isEmpty)
            renderer.clearDays()
            renderer.prepareDays(timeline, at: scroll)
            let pending = try XCTUnwrap(renderer.preparation)
            renderer.clearDays()
            await pending.value
            XCTAssertTrue(pending.isCancelled)
            print("[BENCH] 回首页 \(theme.rawValue) \(reference.count)篇 即时=\(cold.sorted()[2]) 预绘=\(warm.sorted()[2])")
        }
    }

    func testWhiteDustMatchesEveryOpacityIncludingUnalignedTail() {
        // Deliberately offset the surface and leave canaries at both ends.
        let count = 8 + 256 + 7
        var pixels = [UInt8](repeating: 0, count: count * 4 + 2)
        pixels[0] = 13
        pixels[pixels.count - 1] = 71
        var expected = pixels
        for i in 8..<count {
            let opacity = (i - 8) % 256
            let offset = 1 + 4 * i
            pixels[offset + 3] = UInt8(opacity)
            let d = 255 - opacity
            let value = UInt8(255 - (d * d * d + 32512) / 65025)
            for j in 0..<4 { expected[offset + j] = value }
        }
        pixels.withUnsafeMutableBufferPointer { sky_white_dust($0.baseAddress! + 1, Int32(count)) }
        XCTAssertEqual(pixels, expected)
    }

    func testSkyRenderingAndDustBaseline() throws {
        func sha256Hex(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        func ms(_ d: Duration) -> Double {
            Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
        }
        let seed: UInt64 = 0x517c_c1b7_2722_0a95

        // 1. Dark skies strip + landing golden hashes & timing
        for (name, plate, theme) in [
            ("Nebula", SkyNebula, SkyTheme.nebula),
            ("Galaxy", SkyGalaxy, SkyTheme.galaxy),
            ("Fragments", SkyFragments, SkyTheme.fragments),
        ] {
            var buf = Data(count: 816 * 1400 * 4)
            let t0 = ContinuousClock.now
            let ok = buf.withUnsafeMutableBytes {
                sky_paint_strip($0.bindMemory(to: UInt8.self).baseAddress, 816, 1400, 680, plate, seed, -340, nil)
            }
            let t1 = ContinuousClock.now
            XCTAssertEqual(ok, 1)
            let land = buf.withUnsafeBytes {
                sky_landing($0.bindMemory(to: UInt8.self).baseAddress, 816, 1400, 680, plate, 700, 0.5, -0.04, 0.04)
            }
            let w0 = try XCTUnwrap(SkyTexture.window(theme, seed: seed, at: 0, replacing: nil, progress: nil))
            let ts0 = ContinuousClock.now
            let w1 = try XCTUnwrap(SkyTexture.window(theme, seed: seed, at: 0.22, replacing: w0, progress: nil))
            let ts1 = ContinuousClock.now
            XCTAssertEqual(w1.image.width, w0.image.width)
            print("[BENCH] 天空.\(name) strip816x1400=\(String(format: "%.2f", ms(t1 - t0)))ms shift0.22=\(String(format: "%.2f", ms(ts1 - ts0)))ms land=(\(land.x),\(land.offset)) sha=\(sha256Hex(buf))")
        }

        // 2. Stamps, Rims, Trace, Emblems golden hashes
        var stampHash = SHA256()
        var starSrc = Data(count: 176 * 176 * 4)
        starSrc.withUnsafeMutableBytes { sky_paint_stamp($0.bindMemory(to: UInt8.self).baseAddress, 176, SkyStar, 0) }
        for stamp in [SkyStar, SkyNacre, SkyHalo] {
            var d = Data(count: 216 * 216 * 4)
            d.withUnsafeMutableBytes { sky_paint_stamp($0.bindMemory(to: UInt8.self).baseAddress, 216, stamp, 7) }
            stampHash.update(data: d)
        }
        for rim in [SkyCloudEdge, SkyRayEdge, SkyFacetEdge] {
            var d = Data(count: 176 * 176 * 4)
            d.withUnsafeMutableBytes { dst in
                starSrc.withUnsafeBytes { src in
                    sky_paint_rim(dst.bindMemory(to: UInt8.self).baseAddress, 176,
                                  src.bindMemory(to: UInt8.self).baseAddress, 176, rim)
                }
            }
            stampHash.update(data: d)
        }
        do {
            var d = Data(count: 208 * 208 * 4)
            var strip = Data(count: 816 * 1400 * 4)
            _ = strip.withUnsafeMutableBytes {
                sky_paint_strip($0.bindMemory(to: UInt8.self).baseAddress, 816, 1400, 680, SkyNebula, seed, -340, nil)
            }
            d.withUnsafeMutableBytes { dst in
                strip.withUnsafeBytes { src in
                    sky_paint_trace(dst.bindMemory(to: UInt8.self).baseAddress, 208,
                                    src.bindMemory(to: UInt8.self).baseAddress, 816, 1400, 680, 0.5, 700, 0.35, 19)
                }
            }
            stampHash.update(data: d)
        }
        let stampSha = stampHash.finalize().map { String(format: "%02x", $0) }.joined()
        print("[BENCH] StampRimTrace sha=\(stampSha)")

        var emblemHash = SHA256()
        let emblems: [SkyEmblem] = [
            SkyEclipse, SkySolstice, SkyCluster, SkySunCluster, SkyComet, SkySpiral,
            SkyLeaf, SkyOpal, SkyPrism, SkyGilt, SkySurfaceLight, SkyRefraction, SkyDawn, SkyHorizon
        ]
        for kind in emblems {
            for variant in Int32(0)...2 {
                var d = Data(count: 192 * 192 * 4)
                d.withUnsafeMutableBytes { sky_emblem($0.bindMemory(to: UInt8.self).baseAddress, 192, kind, 101, variant) }
                emblemHash.update(data: d)
            }
        }
        let emblemSha = emblemHash.finalize().map { String(format: "%02x", $0) }.joined()
        print("[BENCH] Emblems(14x3) sha=\(emblemSha)")

        // 3. Dust C golden hash
        do {
            let w: Int32 = 576, h: Int32 = 1248, count: Int32 = 3584
            var anchors = [
                SkyDustAnchor(x: 150, y: 300, angle: 0.2, weight: 0.9, day: 0),
                SkyDustAnchor(x: 420, y: 600, angle: -0.4, weight: 1.0, day: 1),
                SkyDustAnchor(x: 260, y: 950, angle: 0.8, weight: 0.85, day: 2),
            ]
            var grains = Array(repeating: SkyGrain(), count: Int(count))
            sky_scatter_dust(&grains, count, w, h, &anchors, Int32(anchors.count), 7351)
            var rgba = Data(count: Int(w * h) * 4)
            rgba.withUnsafeMutableBytes { ptr in
                sky_paint_dust(ptr.bindMemory(to: UInt8.self).baseAddress, w, h, &anchors, Int32(anchors.count), grains, count, 0.48)
            }
            let darkDustSha = sha256Hex(rgba)
            rgba.withUnsafeMutableBytes { sky_white_dust($0.bindMemory(to: UInt8.self).baseAddress, w * h) }
            let whiteDustSha = sha256Hex(rgba)
            print("[BENCH] DustC darkSha=\(darkDustSha) whiteSha=\(whiteDustSha)")
        }

        // 4. SkyRenderer 60-frame dust convergence main-thread timing & allocation
        let calendar = Calendar(identifier: .gregorian)
        let end = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12))!
        let dates = (0..<6).compactMap { calendar.date(byAdding: .day, value: -$0, to: end) }
        let timeline = SkyTimeline(dates, calendar: calendar, seed: seed)
        for theme in [SkyTheme.fragments, .whiteNebula] {
            let art = try XCTUnwrap(SkyArt(theme: theme, seed: seed, at: 0.12 - timeline.last))
            let renderer = SkyRenderer(art: art)
            var times: [Double] = []
            times.reserveCapacity(60)
            var frameBytes = 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for i in 0..<60 {
                let t = CGFloat(i) / 60.0 * 1.4 + 0.30
                var frame = SkyFrame(size: CGSize(width: 393, height: 852), time: t, timeline: timeline,
                                     scroll: 0.12, level: .home, zoom: 2, focus: 0, swipe: 0)
                frame.dustPhase = CGFloat(i + 1) / 62.0
                let f0 = ContinuousClock.now
                autoreleasepool { _ = renderer.draw(frame) }
                let f1 = ContinuousClock.now
                times.append(ms(f1 - f0))
                if frameBytes == 0, let dustLayer = renderer.layer.sublayers?.first(where: { $0.zPosition > 0 }),
                   let cg = dustLayer.contents as! CGImage? {
                    frameBytes = cg.bytesPerRow * cg.height
                }
            }
            CATransaction.commit()
            let sorted = times.sorted()
            let avg = times.reduce(0, +) / Double(times.count)
            let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
            print("[BENCH] DustRenderer.\(theme.rawValue) 60帧 avg=\(String(format: "%.2f", avg))ms p95=\(String(format: "%.2f", p95))ms 每帧画布=\(frameBytes)B 复用=\(renderer.dustBuffers?.reused ?? 0)")
            var idle = SkyFrame(size: CGSize(width: 393, height: 852), time: 2, timeline: timeline,
                                scroll: 0.12, level: .home, zoom: 2, focus: 0, swipe: 0)
            idle.dustPhase = 0
            _ = renderer.draw(idle)
            XCTAssertNil(renderer.dustBuffers)
        }

        // 5. SceneArt theme-switcher still memory baseline
        let idleWindow = Set(SceneArt.window(at: 0, crystal: false, dissolving: false))
        let dragWindow = Set(SceneArt.window(at: 0.35, crystal: false, dissolving: true))
        let stillBytes = 1440 * 3132 * 4
        print("[BENCH] SceneArt idle=\(idleWindow.count)张(\(idleWindow.count * stillBytes / 1048576)MiB) drag=\(dragWindow.count)张(\(dragWindow.count * stillBytes / 1048576)MiB)")
    }
}
