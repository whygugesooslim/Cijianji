import DiaryDomain
import PhotosUI
import SwiftUI

struct ComposerBusyKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

// Present the controller that prepared its own Photos UI. Warming a different
// picker does not prevent a new remote view from opening with a loading screen.
private struct PhotoLibraryPicker: UIViewControllerRepresentable {
    var prepare: Bool
    @Binding var picking: Bool
    @Binding var selection: [PHPickerResult]
    let didOpen: () -> Void

    func makeUIViewController(context: Context) -> Host { Host() }

    func updateUIViewController(_ host: Host, context: Context) {
        guard host.finished == nil else { return }
        guard picking || prepare else { host.standby = nil; return }
        let picker = host.standby ?? Self.makePicker()
        guard picking else {
            host.standby = picker
            picker.loadViewIfNeeded()
            return
        }
        host.standby = nil
        host.selected = { selection = $0 }
        host.finished = { picking = false }
        picker.delegate = host
        picker.presentationController?.delegate = host
        host.show(picker, rejected: { [weak host] in host?.finish(picker) }, opened: didOpen)
    }

    static func dismantleUIViewController(_ host: Host, coordinator: ()) {
        host.reset(dismissing: true)
    }

    private static func makePicker() -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 0
        config.selection = .ordered
        config.preferredAssetRepresentationMode = .current
        return PHPickerViewController(configuration: config)
    }

    final class Host: PickerHost, PHPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
        var standby: PHPickerViewController?
        var selected: (([PHPickerResult]) -> Void)?
        var finished: (() -> Void)?

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard active === picker, let selected else { return }
            self.selected = nil
            // Read originals during the system transition, but only enable a
            // new request once the previous presentation really is gone.
            if !results.isEmpty { selected(results) }
            guard picker.presentingViewController != nil else { finish(picker); return }
            picker.dismiss(animated: true) { [weak self] in self?.finish(picker) }
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            finish(presentationController.presentedViewController)
        }

        func finish(_ picker: UIViewController) {
            guard active === picker else { return }
            let reply = finished
            reset(dismissing: false)
            reply?()
        }

        func reset(dismissing: Bool) {
            (active as? PHPickerViewController)?.delegate = nil
            releasePicker(dismissing: dismissing)
            standby = nil
            selected = nil
            finished = nil
        }
    }
}

// SwiftUI's onAppear runs before a sheet has covered the toolbar.
private struct MediaPanelAppearance: UIViewControllerRepresentable {
    let presented: () -> Void

    final class Observer: UIViewController {
        var presented: (() -> Void)?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presented?()
            presented = nil
        }
    }

    func makeUIViewController(context: Context) -> Observer {
        let observer = Observer()
        observer.view.isUserInteractionEnabled = false
        observer.presented = presented
        return observer
    }

    func updateUIViewController(_ observer: Observer, context: Context) {}
}

struct DiaryComposer: View {
    @Binding var passages: [Passage]
    let editing: Bool
    let book: Notebook
    var turnPreview: ReadingLayout? = nil
    var isReference = false
    private var media: MediaVault { book.store.media }
    let stamp: (UUID) -> AnyView

    private enum Shelf { case media, formatting }
    private struct ImportRequest: Equatable {
        let items: [PHPickerResult]
        let stopping: Bool
        let grant: ImportGrant
    }

    struct ImportGrant: Equatable {
        let ticket: UUID
        let access: UUID

        @MainActor init?(_ book: Notebook) {
            guard let ticket = book.session?.id, let access = book.store.media.session.openID else { return nil }
            self.ticket = ticket
            self.access = access
        }

        @MainActor func current(in book: Notebook) -> Bool {
            !Task.isCancelled && self == ImportGrant(book)
        }

        // The provider creates a new original per slot. It may finish just
        // before a lock or cancellation, even if the copy itself succeeded.
        @MainActor func accept(_ file: MediaFile?, in book: Notebook, slotAvailable: Bool) -> Bool {
            if slotAvailable, current(in: book) { return true }
            if let file, !book.passages.contains(where: { $0.media.contains { $0.id == file.id } }) {
                let media = book.store.media
                try? media.removeOriginal(at: media.url(for: file))
            }
            return false
        }
    }
    @Environment(\.scenePhase) private var phase
    @Environment(\.displayScale) private var displayScale
    @Environment(\.firstScreenImages) private var firstScreen
    @Environment(\.writingImageFailures) private var imageFailures
    @Environment(\.paperHidden) private var hidden
    @Environment(\.diaryResourcesLimited) private var limited
    @Environment(PrivacyLock.self) private var lock: PrivacyLock?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cursor = InkCursor()
    @State private var resumeCursor: InkCursor?
    // Caption editing leaves the insertion point and formatting of the body intact.
    @State private var captionCursor = InkCursor()
    @State private var playback = DiaryPlayback()
    @State private var playbackRegistration = UUID()
    @State private var lookahead = ScrollLookahead()
    @State private var shelf: Shelf?
    @State private var insertion: InsertionPoint?
    @State private var picking = false
    @State private var drawing = false
    @State private var recording = false
    @State private var preview: PhotoPresentation?
    @State private var previewTask: Task<Void, Never>?
    @State private var previewFailed = false
    @State private var photos: [PHPickerResult] = []
    @State private var photoGrant: ImportGrant?
    @State private var batch: PhotoImport?
    @State private var beforeImport: Passage?
    @State private var insertedImages: FirstScreenImages?
    @State private var stoppingImport = false
    @State private var importFailed = false
    @State private var priorMode: Bool?

    private var active: Bool { !hidden && phase == .active && lock?.covered != true }

    private var captioning: Bool { captionCursor.keyboardRequested }
    private var activeCursor: InkCursor { captioning ? captionCursor : cursor }

    private var importRequest: ImportRequest? {
        guard active, !photos.isEmpty, let grant = ImportGrant(book) else { return nil }
        // Resuming after an unlock may show the completed slots, but cannot restart old providers.
        return ImportRequest(items: photos, stopping: stoppingImport || grant != photoGrant, grant: grant)
    }

    var body: some View {
        let request = importRequest
        GeometryReader { bounds in
            let viewport = bounds.size
            let width = viewport.width
            let beside = editing && SkyPlatform.largeScreen && photos.isEmpty && PaperMeasure.toolsFit(in: viewport)
            VStack(spacing: 0) {
                page(width: width, viewportHeight: viewport.height, beside: beside)
                    .environment(\.firstScreenImages, insertedImages ?? firstScreen)
                    .allowsHitTesting(photos.isEmpty)
                    .overlay(alignment: .bottomLeading) {
                        if beside { marginTools(width: width).modifier(PaperControls()) }
                    }
                if editing && !beside { toolbar(width: width).modifier(PaperControls()) }
            }
            .onChange(of: beside) { if !beside && activeCursor.keyboardRequested { shelf = nil } }
            .allowsHitTesting(!picking)
            .task(id: request) {
                if let request { await importPhotos(request, began: Date(), viewport: viewport) }
            }
            .fullScreenCover(isPresented: $drawing, onDismiss: book.discardMark) {
                SketchSheet(vault: media, began: markMedia) { sketch, start in
                    let block = DiaryBlock(kind: .drawing, assets: [sketch])
                    let targets = Self.insertionTargets(block, viewport: viewport, scale: displayScale)
                    let images = try await FirstScreenImages.prepare(targets, in: media, priority: 3)
                    guard active, insert(block, began: start) else { throw JournalFailure.busy }
                    insertedImages = images
                }
                .background { mediaAppearance }
            }
            .onChange(of: bounds.size) { _, _ in activeCursor.editor?.revealCaret() }
        }
        .preference(key: ComposerBusyKey.self, value: picking || !photos.isEmpty ||
                    (SkyPlatform.largeScreen && (drawing || recording || preview != nil || (hidden && !isReference))))
        .onChange(of: editing, initial: true) { _, value in
            guard priorMode != value else { return }
            priorMode = value
            cursor.reset()
            captionCursor.reset()
            shelf = nil
            if value {
                book.bodyCursor = cursor
                book.captionCursor = captionCursor
                focusLast()
            } else { recording = false }
        }
        .onChange(of: editing && photos.isEmpty && !recording && !drawing &&
                  cursor.insertion(in: passages)?.blockID != cursor.blockID) { _, invalid in
            guard invalid, let point = cursor.insertion(in: passages) else { return }
            cursor.focus(passage: point.passageID, block: point.blockID)
        }
        .onChange(of: activeCursor.keyboardOpen) { _, open in
            if open { shelf = nil }
            if SkyPlatform.largeScreen && editing { lookahead.rememberPosition(activeCursor) }
        }
        .onChange(of: hidden) { _, hidden in
            guard editing else { return }
            if hidden {
                if activeCursor.keyboardRequested {
                    resumeCursor = activeCursor
                    activeCursor.dismiss()
                }
            } else if let resumeCursor {
                self.resumeCursor = nil
                if let passage = resumeCursor.passageID, let block = resumeCursor.blockID, active {
                    resumeCursor.focus(passage: passage, block: block)
                }
            }
        }
        .onChange(of: limited) { _, value in
            if value { lookahead.cancelAll() }
        }
        .onAppear {
            lock?.trackMedia(playbackRegistration, clear: { [weak playback] in playback?.stop() }, restore: {})
        }
        .onChange(of: playback.pageAction(passages, in: media, hidden: hidden,
                                        phase: phase, covered: lock?.covered == true)) { _, action in
            action.apply(to: playback)
        }
        .onChange(of: active) { _, available in
            if !available {
                insertedImages?.clear()
                previewTask?.cancel()
                lookahead.cancelAll()
            }
        }
        .onDisappear {
            insertedImages?.clear()
            previewTask?.cancel()
            lookahead.cancelAll()
            cursor.dismiss()
            captionCursor.dismiss()
            lock?.forgetMedia(playbackRegistration)
            playback.stop()
        }
        .task(id: playback.playing) { await playback.followPlayback() }
        .background {
            if editing {
                PhotoLibraryPicker(prepare: active && !limited && shelf == .media && !drawing && !recording,
                                   picking: $picking, selection: $photos) { shelf = nil }
            }
        }
        .alert("部分照片无法读入，请检查原件能否打开后再试。", isPresented: $importFailed) {
            Button("好") {}
        }
        .alert("图片暂时无法打开", isPresented: $previewFailed) {
            Button("好") {}
        }
        .sheet(isPresented: $recording, onDismiss: {
            insertion = nil
            book.discardMark()
        }) {
            if let anchor = insertion, let ticket = book.session?.id {
                RecordSheet(book: book, ticket: ticket, anchor: anchor) { tail in
                    guard ticket == book.session?.id else { return }
                    cursor.focus(passage: anchor.passageID, block: tail, fromStart: true)
                }
                .background { mediaAppearance }
            }
        }
        .fullScreenCover(item: $preview) {
            ImageViewer(photo: $0, vault: media)
        }
    }

    typealias MediaTarget = (file: MediaFile, pixels: Int, minY: CGFloat, maxY: CGFloat)
    private static let passageSpacing: CGFloat = 17

    /// One immutable snapshot for predicting, dragging and finally presenting
    /// the same day. Rows use the fit of the whole mosaic, even at a page cut.
    @MainActor final class ReadingLayout {
        let source: [Passage]
        let grouped: [Passage]
        let sizing: (room: CGFloat, bodySize: CGFloat)
        let viewport: CGSize
        let scale: CGFloat
        let face: JournalFace
        let heights = TextHeights()
        private(set) var targets: [MediaTarget] = []
        fileprivate(set) var blockCounts: [UUID: Int] = [:]
        fileprivate(set) var photoRows: [UUID: [DiaryImages.Row]] = [:]

        init(_ source: [Passage], viewport: CGSize, scale: CGFloat) {
            self.source = source
            grouped = source.map(\.groupingPhotos)
            sizing = DiaryComposer.pageLayout(grouped, editing: false)
            self.viewport = viewport
            self.scale = scale
            face = .current
            targets = DiaryComposer.mediaTargets(in: grouped, width: viewport.width, viewportHeight: viewport.height,
                                                 scale: scale, yRange: 0...viewport.height, heights: heights, preview: self)
        }

        func fits(_ size: CGSize, scale: CGFloat) -> Bool {
            size == viewport && scale == self.scale && face == .current
        }
    }

    // A single scroll view keeps just the last layout's scalar measurements.
    // No attributed strings, images or prior revisions survive a new layout.
    final class TextHeights {
        fileprivate struct Entry {
            let block: DiaryBlock
            let height: CGFloat
        }
        fileprivate var width: CGFloat = 0
        fileprivate var bodySize: CGFloat = 0
        fileprivate var editing = false
        fileprivate var face: JournalFace?
        fileprivate var entries: [UUID: Entry] = [:]
        #if DEBUG
        fileprivate(set) var measurements = 0
        #endif
    }

    static func mediaTargets(in passages: [Passage], width: CGFloat, viewportHeight: CGFloat, scale: CGFloat,
                             editing: Bool = false, yRange: ClosedRange<CGFloat>? = nil,
                             heights: TextHeights? = nil, preview: ReadingLayout? = nil)
    -> [MediaTarget] {
        var next: [UUID: TextHeights.Entry] = [:]
        defer { heights?.entries = next }
        #if DEBUG
        heights?.measurements = 0
        #endif
        let hasImages = passages.contains { $0.blocks.contains { $0.kind == .photo || $0.kind == .drawing } }
        guard hasImages || preview != nil else { return [] }
        let range = yRange ?? (0...(editing ? CGFloat.greatestFiniteMagnitude : max(1, viewportHeight) * 1.5))
        let (breathingRoom, bodySize) = preview?.sizing ?? pageLayout(passages, editing: editing)
        let measure = PaperMeasure(width: width, room: breathingRoom)
        let contentWidth = measure.text
        if let heights {
            let face = JournalFace.current
            if heights.width != contentWidth || heights.bodySize != bodySize || heights.face != face || heights.editing != editing {
                heights.entries.removeAll()
                heights.width = contentWidth
                heights.bodySize = bodySize
                heights.editing = editing
                heights.face = face
            }
            next.reserveCapacity(heights.entries.count)
        }
        // Match InkEditor instead of guessing a line count from character
        // counts. Latin text, headings, captions and indents differ greatly.
        func textHeight(_ block: DiaryBlock) -> CGFloat {
            if let last = heights?.entries[block.id], last.block == block {
                next[block.id] = last
                return last.height
            }
            #if DEBUG
            heights?.measurements += 1
            #endif
            let text = JournalTypography.page(block, bodySize: bodySize, editing: editing)
            let rect = text.boundingRect(with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            let height = max(block.supportsCaption ? 22 : 32, ceil(rect.height))
            if heights != nil { next[block.id] = .init(block: block, height: height) }
            return height
        }
        var cursorY = measure.top
        var result: [MediaTarget] = []
        for passage in passages {
            if cursorY > range.upperBound { return result }
            let empty = passage.isEmpty
            if !editing && empty { continue }
            if cursorY > measure.top { cursorY += passageSpacing }
            for (index, block) in passage.blocks.enumerated() {
                if cursorY > range.upperBound { return result }
                preview?.blockCounts[passage.id] = index + 1
                if block.kind == .text {
                    guard !block.text.isEmpty else { continue }
                    // Text-only pages need no second typesetting pass. The
                    // editor's minimum height gives a safe upper bound on rows.
                    cursorY += (hasImages ? textHeight(block) : 32) + 6
                } else if block.kind == .audio {
                    cursorY += CGFloat(block.assets.count) * 50 + 8
                } else {
                    cursorY += 4
                    for row in measure.rows(for: block) {
                        let endY = cursorY + row.height
                        if endY >= range.lowerBound && cursorY <= range.upperBound {
                            preview?.photoRows[block.id, default: []].append(row)
                            for file in row.photos {
                                let size = CGSize(width: row.height * DiaryImages.ratio(file), height: row.height)
                                let px = DiaryImages.targetPixels(for: size, file: file, scale: scale)
                                result.append((file, px, cursorY, endY))
                            }
                        }
                        cursorY = endY + DiaryImages.gap
                        if cursorY > range.upperBound { return result }
                    }
                    cursorY += 10 - DiaryImages.gap
                    if cursorY <= range.upperBound, !block.caption.isEmpty { cursorY += 6 + textHeight(block) }
                }
            }
            if !empty { cursorY += 41 } // Stamp minimum height plus its top inset.
        }
        if editing && yRange == nil {
            result.removeAll { $0.maxY < cursorY - viewportHeight }
        }
        return result
    }

    // One measure for the whole entry. Do no counting or reflow while typing.
    static func pageLayout(_ passages: [Passage], editing: Bool) -> (room: CGFloat, bodySize: CGFloat) {
        let base = InkParagraph.body.size
        guard !editing else { return (0, base) }
        var remaining = 240
        var hasImage = false
        for passage in passages {
            for block in passage.blocks {
                if (block.kind == .photo || block.kind == .drawing) && !block.assets.isEmpty { hasImage = true }
                remaining -= block.text.utf16.prefix(remaining).count + block.assets.count * 120
                if remaining <= 0 { return (0, base) }
            }
        }
        // A single picture already holds the page. Keep the layout margins,
        // but give all its passages the same type as a long entry.
        let room = CGFloat(remaining) / 240
        if hasImage { return (room, base) }
        // A sentence gets the full measure. Longer entries ease back to the writing size.
        let fraction = min(1, CGFloat(remaining) / 224)
        var size = base + (24 - base) * fraction * fraction
        for passage in passages {
            for block in passage.blocks where block.hasFormatting {
                size = min(size, JournalTypography.readingLimit(block))
            }
        }
        return (room, (size * 2).rounded() / 2)
    }

    private func page(width: CGFloat, viewportHeight: CGFloat, beside: Bool) -> some View {
        let (breathingRoom, bodySize) = turnPreview?.sizing ?? Self.pageLayout(passages, editing: editing)
        let measure = PaperMeasure(width: width, room: breathingRoom)
        let shown = turnPreview.map { layout in passages.filter { layout.blockCounts[$0.id] != nil } } ?? passages
        return ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: Self.passageSpacing) {
                    ForEach(shown) { draft in
                        // Autosave sees each successful import. The paper keeps
                        // its last complete layout until the final rows are ready.
                        let passage = beforeImport.flatMap { $0.id == draft.id ? $0 : nil } ?? draft
                        let active = !editing || activeCursor.passageID == passage.id
                        if editing || !passage.isEmpty {
                            VStack(spacing: 6) {
                                let count = turnPreview?.blockCounts[passage.id] ?? passage.blocks.count
                                ForEach(passage.blocks.prefix(count)) { block in
                                    content(block, in: passage, measure: measure,
                                            viewportHeight: viewportHeight, bodySize: bodySize)
                                        .id(block.id)
                                }
                                if !passage.isEmpty {
                                    stamp(passage.id)
                                        .frame(maxWidth: measure.text, alignment: .trailing)
                                        .modifier(PaperControls())
                                }
                            }
                            .opacity(active ? 1 : 0.62)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: active)
                        }
                    }
                }
                .padding(.horizontal, measure.inset)
                .padding(.top, measure.top)
                .padding(.bottom, editing ? (beside ? 40 : 28) : 52)
                .frame(maxWidth: .infinity)
                .background(ScrollViewBridge { lookahead.scrollView = $0 })
            }
            .onScrollPhaseChange { _, phase in
                guard SkyPlatform.largeScreen, phase == .idle, turnPreview == nil else { return }
                lookahead.rememberPosition(activeCursor)
            }
            .onScrollGeometryChange(for: CGRect.self) { geo in
                // A horizontal preview cannot be scrolled. Its first screen
                // is already held; start vertical lookahead only on handoff.
                turnPreview == nil ? CGRect(origin: geo.contentOffset, size: geo.containerSize) : .zero
            } action: { old, new in
                guard turnPreview == nil else { return }
                if SkyPlatform.largeScreen, old.width > 0, old.width != new.width {
                    lookahead.restorePosition(activeCursor)
                }
                lookahead.update(offsetY: new.minY, previousY: old.minY,
                                 viewportHeight: new.height > 0 ? new.height : viewportHeight,
                                 width: width, scale: displayScale, passages: passages,
                                 editing: editing, vault: media, active: active,
                                 initial: editing || isReference ? nil : book.page.flatMap { book.readingLayouts[$0.day]?.heights })
            }
            .defaultScrollAnchor(editing ? .bottom : .top, for: .initialOffset)
            .defaultScrollAnchor(UnitPoint(x: 0.5, y: 0.32 * breathingRoom * breathingRoom * breathingRoom),
                                 for: .alignment)
            .scrollDismissesKeyboard(.interactively)
            .mask(LinearGradient(stops: [
                .init(color: .clear, location: 0), .init(color: .black, location: 0.03),
                .init(color: .black, location: 0.95), .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom))
            .onChange(of: activeCursor.wantsFocus) { _, id in
                if let id { scroll.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private func content(_ block: DiaryBlock, in passage: Passage, measure: PaperMeasure,
                                      viewportHeight: CGFloat, bodySize: CGFloat) -> some View {
        if block.kind == .text {
            if !block.text.isEmpty || (editing && (passage.isEmpty || cursor.blockID == block.id)) {
                input(block, in: passage, cursor: cursor, bodySize: bodySize)
                    .frame(maxWidth: measure.text)
            }
        } else if let index = passage.blocks.firstIndex(where: { $0.id == block.id }) {
            VStack(spacing: 6) {
                AttachmentBlock(block: block,
                                previous: editing ? passage.neighbor(of: index, direction: -1).map { passage.blocks[$0] } : nil,
                                next: editing ? passage.neighbor(of: index, direction: 1).map { passage.blocks[$0] } : nil,
                                previewRows: turnPreview.map { $0.photoRows[block.id] ?? [] },
                                measure: measure, editing: editing, vault: media, playback: playback) {
                    shelf = nil
                    captionCursor.focus(passage: passage.id, block: block.id)
                } viewImage: { file in
                    activeCursor.dismiss()
                    playback.stop()
                    openPreview(file, drawing: block.kind == .drawing, viewport: CGSize(width: measure.text, height: viewportHeight))
                } change: { command in
                    guard editing else { return }
                    cursor.editor?.settleComposition()
                    captionCursor.editor?.settleComposition()
                    captionCursor.dismiss()
                    guard let current = passages.firstIndex(where: { $0.id == passage.id }) else { return }
                    if case .remove(let id) = command, playback.fileID == id { playback.stop() }
                    if let target = passages[current].changeAttachment(block.id, command, focused: cursor.blockID) {
                        let fromStart: Bool
                        switch command {
                        case .insertText(let after): fromStart = after
                        case .joinPrevious: fromStart = true
                        default: fromStart = false
                        }
                        cursor.focus(passage: passage.id, block: target, fromStart: fromStart)
                    }
                }
                if block.supportsCaption && (!block.caption.isEmpty ||
                    (editing && captioning && captionCursor.blockID == block.id)) {
                    input(block, in: passage, cursor: captionCursor, bodySize: bodySize)
                        .frame(maxWidth: measure.text)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func input(_ block: DiaryBlock, in passage: Passage, cursor: InkCursor, bodySize: CGFloat) -> some View {
        InkEditor(block: block, passageID: passage.id, editing: editing,
                  requested: cursor.wantsFocus == block.id, cursor: cursor, bodySize: bodySize) { previous, updated in
            guard editing, let index = passages.firstIndex(where: { $0.id == passage.id }) else { return }
            passages[index].replaceText(updated, replacing: previous, at: Date())
        }
        .focusEffectDisabled(SkyPlatform.largeScreen)
    }

    private func writingTools(beside: Bool) -> some View {
        DiaryWritingTools(add: { toggle(.media, beside: beside) },
                          format: { toggle(.formatting, beside: beside) },
                          dismissKeyboard: keyboard,
                          keyboardPresented: activeCursor.keyboardRequested || shelf != nil,
                          captioning: captioning, inMargins: beside)
    }

    // Neither opening a palette nor moving the docked keyboard should
    // replace the text view or change the width of a line being composed.
    private func marginTools(width: CGFloat) -> some View {
        let margin = (width - PaperMeasure.fullText) / 2
        return VStack(alignment: .leading, spacing: 12) {
            if let shelf, !captioning {
                palette(shelf)
                    .frame(width: PaperMeasure.paletteWidth)
                    .frame(width: margin)
                    .transition(.opacity)
            }
            writingTools(beside: true)
                .padding(.leading, PaperMeasure.dateInset(width))
                .padding(.trailing, width * 0.075)
        }
        .padding(.bottom, 20)
    }

    @ViewBuilder private func toolbar(width: CGFloat) -> some View {
        if photos.isEmpty {
            writingTools(beside: false)
                .padding(.horizontal, max(16, width * (SkyPlatform.largeScreen ? 0.079 : 0.06), (width - 820) / 2))
                .padding(.top, 6)
                .padding(.bottom, SkyPlatform.largeScreen ? 14 : 6)
        } else {
            HStack {
                ProgressView(value: Double(batch?.completed ?? 0), total: Double(photos.count))
                    .tint(Color(uiColor: InkTone.gold.color))
                    .accessibilityLabel("正在保存照片")
                Button { stoppingImport = true } label: {
                    JournalGlyph.close
                }
                .disabled(stoppingImport)
                .buttonStyle(JournalButtonStyle())
                .accessibilityLabel("停止导入剩余照片")
                .accessibilityIdentifier("editor.stopImport")
            }
            .padding(.horizontal, width * 0.107)
            .frame(height: 56)
        }
        if let shelf {
            palette(shelf)
                .frame(maxWidth: SkyPlatform.largeScreen ? 406 : .infinity)
                .padding(.horizontal, 14)
                .padding(.bottom, 6)
                .transition(.opacity)
        }
    }

    private func palette(_ panel: Shelf) -> some View {
        Group {
            switch panel {
            case .formatting:
                InkPalette(style: cursor.style) { cursor.editor?.apply($0) }
            case .media:
                HStack(spacing: 2) {
                    mediaButton("照片", .photo, "editor.photo", highlighted: picking) {
                        guard let grant = ImportGrant(book) else { return }
                        photoGrant = grant
                        picking = true
                    }
                    mediaButton("录音", .sound, "editor.audio", highlighted: recording) {
                        DiaryPlayback.stopCurrent()
                        recording = true
                    }
                    mediaButton("手绘", .nib, "editor.sketch", highlighted: drawing) { drawing = true }
                }
                .padding(10)
            }
        }
        .modifier(WritingGlass(shape: RoundedRectangle(cornerRadius: 28, style: .continuous)))
    }

    private var mediaAppearance: some View {
        MediaPanelAppearance { shelf = nil }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func mediaButton(_ label: String, _ glyph: JournalGlyph, _ id: String,
                             highlighted: Bool, action: @escaping () -> Void) -> some View {
        Button {
            guard !picking, !recording, !drawing else { return }
            playback.stop()
            cursor.editor?.settleComposition()
            guard let point = cursor.insertion(in: passages) else { return }
            insertion = point
            action()
        } label: {
            VStack(spacing: 6) {
                glyph
                Text(label).font(.system(size: 12, design: .serif))
            }
            .foregroundStyle(highlighted ? WritingInk.gold : Color.primary.opacity(0.82))
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(WritingInk.gold.opacity(highlighted ? 0.12 : 0), in: Capsule())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: highlighted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func focusLast() {
        guard let last = passages.last, let block = last.blocks.last(where: { $0.kind == .text }) else { return }
        cursor.focus(passage: last.id, block: block.id)
    }

    private func toggle(_ panel: Shelf, beside: Bool) {
        guard photos.isEmpty else { return }
        if beside {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.21)) { shelf = shelf == panel ? nil : panel }
            return
        }
        if shelf == panel {
            shelf = nil
            keyboard()
            return
        }
        cursor.dismiss()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.21)) { shelf = panel }
    }

    private func keyboard() {
        if captioning { captionCursor.dismiss(); return }
        if cursor.keyboardRequested || shelf != nil {
            cursor.dismiss()
            shelf = nil
        } else if let block = cursor.blockID, let passage = cursor.passageID {
            cursor.focus(passage: passage, block: block)
        } else {
            focusLast()
        }
    }

    private func markMedia(_ time: Date) {
        if let id = insertion?.passageID { book.markStart(id, at: time) }
    }

    // The selected group can be hundreds of photos long. Only its insertion
    // edge and the rows that will sit above the restored caret can appear now.
    static func insertionTargets(_ block: DiaryBlock, viewport: CGSize, scale: CGFloat) -> [MediaTarget] {
        let rows = mediaTargets(in: [Passage(blocks: [block])], width: viewport.width,
                                viewportHeight: viewport.height, scale: scale, editing: true,
                                yRange: 0...CGFloat.greatestFiniteMagnitude)
        guard let first = rows.first, let last = rows.last else { return [] }
        return rows.filter { $0.minY < first.minY + viewport.height || $0.maxY > last.maxY - viewport.height }
    }

    private func importPhotos(_ request: ImportRequest, began: Date, viewport: CGSize) async {
        let grant = request.grant
        guard grant.current(in: book) else { return }
        guard editing, let anchor = insertion, batch != nil || !request.stopping else { finishImport(); return }
        media.beginWriteActivity()
        defer { media.endWriteActivity() }
        if batch == nil {
            beforeImport = passages.first { $0.id == anchor.passageID }
            markMedia(began)
            batch = PhotoImport(anchor: anchor, began: began)
        }
        guard let current = batch else { return }
        let items = request.items
        for offset in items.indices.dropFirst(request.stopping ? items.count : current.completed) {
            guard grant.current(in: book), batch?.id == current.id else { return }
            let file = try? await DiaryImages.importPhoto(items[offset].itemProvider, in: media)
            let available = active && !stoppingImport && batch?.id == current.id && batch?.completed == offset
            guard grant.accept(file, in: book, slotAvailable: available) else { return }
            guard let index = passages.firstIndex(where: { $0.id == anchor.passageID }) else {
                if let file { try? media.removeOriginal(at: media.url(for: file)) }
                importFailed = true
                finishImport()
                return
            }
            if batch?.append(file, to: &passages[index]) != true, let file {
                try? media.removeOriginal(at: media.url(for: file))
            }
        }
        guard grant.current(in: book), batch?.id == current.id else { return }
        var failed = batch?.failed == true
        if let tailID = batch?.tailID, let passage = passages.first(where: { $0.id == anchor.passageID }),
           let tail = passage.blocks.firstIndex(where: { $0.id == tailID }), tail > 0 {
            let targets = Self.insertionTargets(passage.blocks[tail - 1], viewport: viewport, scale: displayScale)
            do {
                let images = try await FirstScreenImages.prepare(targets, in: media, priority: 3)
                guard grant.current(in: book), batch?.id == current.id, active else { return }
                insertedImages = images
            } catch {
                guard grant.current(in: book), batch?.id == current.id, active else { return }
                failed = true
            }
        }
        importFailed = failed
        finishImport()
    }

    private func finishImport() {
        book.discardMark()
        if let anchor = insertion {
            cursor.focus(passage: anchor.passageID, block: batch?.tailID ?? anchor.blockID,
                         fromStart: batch?.tailID != nil)
        }
        beforeImport = nil
        stoppingImport = false
        photoGrant = nil
        batch = nil
        insertion = nil
        photos = []
    }

    private func openPreview(_ file: MediaFile, drawing: Bool, viewport: CGSize) {
        previewTask?.cancel()
        guard let access = media.session.openID else { return }
        let window = lookahead.scrollView?.window?.bounds.size ?? viewport
        let pixels = DiaryImages.previewPixels(for: window, file: file, scale: displayScale)
        previewTask = Task {
            do {
                let image = try await DiaryImages.load(file, in: media, pixels: pixels, priority: 3, cacheResult: false)
                try Task.checkCancellation()
                guard active, media.session.openID == access else { return }
                preview = PhotoPresentation(file: file, drawing: drawing, image: image)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), active, media.session.openID == access else { return }
                imageFailures?.record(file.id)
                previewFailed = true
            }
        }
    }

    private func insert(_ block: DiaryBlock, began: Date) -> Bool {
        guard editing, let anchor = insertion,
              let index = passages.firstIndex(where: { $0.id == anchor.passageID }),
              let tail = passages[index].insert(block, at: anchor, began: began) else { return false }
        cursor.focus(passage: anchor.passageID, block: tail, fromStart: true)
        insertion = nil
        return true
    }
}

private struct ScrollViewBridge: UIViewRepresentable {
    let attach: (UIScrollView) -> Void

    final class Anchor: UIView {
        var attach: ((UIScrollView) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            var parent = superview
            while let current = parent {
                if let scroll = current as? UIScrollView {
                    attach?(scroll)
                    return
                }
                parent = current.superview
            }
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.attach = attach
        return view
    }

    func updateUIView(_ uiView: Anchor, context: Context) {
        uiView.attach = attach
    }
}

@MainActor
final class ScrollLookahead {
    weak var scrollView: UIScrollView?
    private var position: PaperPosition?

    // The editor follows the caret while typing. With the keyboard dismissed
    // it should keep the same visible line as the reader, even mid-paragraph.
    func rememberPosition(_ cursor: InkCursor) {
        guard !cursor.keyboardRequested, let scrollView else { position = nil; return }
        let anchor = position ?? PaperPosition()
        anchor.remember(scrollView)
        position = anchor
    }

    func restorePosition(_ cursor: InkCursor) {
        guard !cursor.keyboardRequested, let scrollView else { return }
        position?.restore(scrollView)
    }

    private struct Request {
        let pixels: Int
        let token: UUID
        let task: Task<Void, Never>
    }

    private struct Layout: Equatable {
        let passages: [Passage]
        let width: CGFloat
        let scale: CGFloat
        let editing: Bool
        let face: JournalFace
    }

    private var layout: Layout?
    private(set) var heights = DiaryComposer.TextHeights()
    private var rows: [DiaryComposer.MediaTarget] = []
    private var measuredThrough: CGFloat = 0
    private var tasks: [UUID: Request] = [:]
    private var lastSample = ContinuousClock.now
    private var velocity: CGFloat = 0

    static func range(offsetY: CGFloat, height: CGFloat, velocity: CGFloat, decodeTime: TimeInterval,
                      limited: Bool) -> ClosedRange<CGFloat> {
        let avg = CGFloat(min(0.15, max(0.008, decodeTime)))
        // A row contains up to three photos. Two decode slots may need
        // two passes before the entire leading row is ready.
        let extra = abs(velocity) < 40 ? 0 : abs(velocity) * avg * 2
        let forward = limited ? 0.35 * height : min(2 * height, 0.5 * height + extra)
        let backward = (limited ? 0.25 : 0.5) * height
        let before = velocity >= 0 ? backward : forward
        let after = velocity >= 0 ? forward : backward
        return (offsetY - before)...(offsetY + height + after)
    }

    func update(offsetY: CGFloat, previousY: CGFloat, viewportHeight: CGFloat, width: CGFloat,
                scale: CGFloat, passages: [Passage], editing: Bool, vault: MediaVault, active: Bool,
                initial: DiaryComposer.TextHeights? = nil) {
        guard active, !vault.session.locked else {
            cancelAll()
            return
        }
        let now = ContinuousClock.now
        let elapsed = lastSample.duration(to: now)
        lastSample = now
        let dt = min(0.25, max(0.004, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18))
        let rawVy = (offsetY - previousY) / CGFloat(dt)
        velocity = velocity * 0.55 + rawVy * 0.45

        let height = max(200, viewportHeight)
        let window = Self.range(offsetY: offsetY, height: height, velocity: velocity,
                                decodeTime: DiaryImages.averageDecodeTime, limited: DiaryImages.constrained)
        let minY = window.lowerBound, maxY = window.upperBound

        let next = Layout(passages: passages, width: width, scale: scale, editing: editing, face: JournalFace.current)
        if layout == nil, let initial {
            // Copy-on-write. Scrolling must not grow a retained neighbour's
            // first-screen measurements into an entire day's layout.
            heights.width = initial.width
            heights.bodySize = initial.bodySize
            heights.face = initial.face
            heights.entries = initial.entries
        }
        if next != layout || maxY > measuredThrough {
            layout = next
            // Extend in screen-sized steps, never typeset a long tail just
            // because a preview has become the current paper.
            measuredThrough = editing ? .greatestFiniteMagnitude : max(0, maxY) + height
            rows = DiaryComposer.mediaTargets(in: passages, width: width, viewportHeight: height,
                                              scale: scale, editing: editing, yRange: 0...measuredThrough,
                                              heights: heights)
        }
        let targets = rows.filter { $0.minY <= maxY && $0.maxY >= minY }
        let keep = Set(targets.map(\.file.id))
        for (id, request) in tasks where !keep.contains(id) {
            request.task.cancel()
            tasks.removeValue(forKey: id)
        }
        // Visible cells already hold their own bitmaps. On a large phone those
        // can exceed the low-power LRU. A miss there must not start another
        // decode of a displayed photo on every scroll event.
        let visible = Set(targets.filter { $0.maxY >= offsetY && $0.minY < offsetY + height }.map(\.file.id))
        DiaryImages.trim(keeping: visible)
        let ahead = targets.filter { $0.maxY < offsetY || $0.minY >= offsetY + height }

        let leadingEdge = velocity >= 0 ? (offsetY + height) : offsetY
        let leadingMissing = ahead.contains { item in
            let near = velocity >= 0
                ? (item.minY <= leadingEdge + 0.5 * height && item.maxY >= offsetY)
                : (item.maxY >= leadingEdge - 0.5 * height && item.minY <= offsetY + height)
            return near && DiaryImages.cached(item.file, in: vault, pixels: item.pixels) == nil
        }
        let slowdown = leadingMissing ? min(1, max(0, (abs(velocity) - 150) / height)) : 0
        let normal = UIScrollView.DecelerationRate.normal.rawValue
        scrollView?.decelerationRate = .init(rawValue: normal + (UIScrollView.DecelerationRate.fast.rawValue - normal) * slowdown)

        let sorted = ahead.sorted { a, b in
            let da = abs(((a.minY + a.maxY) * 0.5) - leadingEdge)
            let db = abs(((b.minY + b.maxY) * 0.5) - leadingEdge)
            return da < db
        }
        for item in sorted {
            let id = item.file.id
            if DiaryImages.cached(item.file, in: vault, pixels: item.pixels) != nil || tasks[id]?.pixels == item.pixels {
                continue
            }
            tasks[id]?.task.cancel()
            let token = UUID()
            let task = Task { [weak self] in
                _ = try? await DiaryImages.load(item.file, in: vault, pixels: item.pixels, priority: 2)
                if self?.tasks[id]?.token == token { self?.tasks.removeValue(forKey: id) }
            }
            tasks[id] = Request(pixels: item.pixels, token: token, task: task)
        }
    }

    func cancelAll() {
        for request in tasks.values { request.task.cancel() }
        layout = nil
        measuredThrough = 0
        heights = DiaryComposer.TextHeights()
        rows.removeAll()
        velocity = 0
        tasks.removeAll()
        scrollView?.decelerationRate = .normal
    }
}
