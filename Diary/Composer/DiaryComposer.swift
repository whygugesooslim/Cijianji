import PhotosUI
import SwiftUI

struct ComposerBusyKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

struct DiaryComposer: View {
    @Binding var passages: [Passage]
    let editing: Bool
    let media: MediaVault
    let markStart: (UUID, Date) -> Void
    let discardMark: () -> Void
    let stamp: (UUID) -> AnyView

    private enum Shelf { case media, formatting }
    private struct Preview: Identifiable {
        let file: MediaFile
        let drawing: Bool
        var id: UUID { file.id }
    }
    @Environment(\.scenePhase) private var phase
    @Environment(PrivacyLock.self) private var lock: PrivacyLock?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cursor = InkCursor()
    // Caption editing leaves the insertion point and formatting of the body intact.
    @State private var captionCursor = InkCursor()
    @State private var playback = DiaryPlayback()
    @State private var shelf: Shelf?
    @State private var insertion: InsertionPoint?
    @State private var picking = false
    @State private var drawing = false
    @State private var recording = false
    @State private var preview: Preview?
    @State private var photos: [PhotosPickerItem] = []
    @State private var batch: PhotoImport?
    @State private var importFailed = false
    @State private var priorMode: Bool?

    private var active: Bool { phase == .active && lock?.covered != true }

    private var captioning: Bool { captionCursor.keyboardOpen || captionCursor.wantsFocus != nil }
    private var activeCursor: InkCursor { captioning ? captionCursor : cursor }

    var body: some View {
        GeometryReader { bounds in
            let width = bounds.size.width
            VStack(spacing: 0) {
                page(width: width)
                    .allowsHitTesting(photos.isEmpty)
                if editing { toolbar(width: width) }
            }
            .onChange(of: bounds.size.height) { _, _ in activeCursor.editor?.revealCaret() }
        }
        .preference(key: ComposerBusyKey.self, value: !photos.isEmpty)
        .onChange(of: editing, initial: true) { _, value in
            guard priorMode != value else { return }
            priorMode = value
            cursor.reset()
            captionCursor.reset()
            shelf = nil
            if value { focusLast() }
        }
        .onChange(of: passages.map(\.id)) { _, ids in
            if editing, !ids.contains(where: { $0 == cursor.passageID }) { focusLast() }
        }
        .onChange(of: activeCursor.keyboardOpen) { _, open in if open { shelf = nil } }
        .onChange(of: active) { _, available in if !available { playback.pause() } }
        .onDisappear {
            cursor.dismiss()
            captionCursor.dismiss()
            playback.stop()
        }
        .task(id: playback.playing) { await playback.followPlayback() }
        .photosPicker(isPresented: $picking, selection: $photos, maxSelectionCount: nil,
                      selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current)
        .task(id: active ? photos : []) {
            if active && !photos.isEmpty { await importPhotos(photos, began: Date()) }
        }
        .alert("部分照片无法读入，请检查原件能否打开后再试。", isPresented: $importFailed) {
            Button("好") {}
        }
        .sheet(isPresented: $recording, onDismiss: discardMark) {
            RecordSheet(vault: media, began: markMedia) { clip, start in insert(.audio, files: [clip], began: start) }
        }
        .fullScreenCover(isPresented: $drawing, onDismiss: discardMark) {
            SketchSheet(vault: media, began: markMedia) { sketch, start in insert(.drawing, files: [sketch], began: start) }
        }
        .fullScreenCover(item: $preview) { ImageViewer(file: $0.file, vault: media, drawing: $0.drawing) }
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
            for block in passage.blocks where block.rtf != nil {
                size = min(size, JournalTypography.readingLimit(block))
            }
        }
        return (room, (size * 2).rounded() / 2)
    }

    private func page(width: CGFloat) -> some View {
        let (breathingRoom, bodySize) = Self.pageLayout(passages, editing: editing)
        let inset = min(72, max(20, width * (0.107 + breathingRoom * 0.014)))
        return ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 17) {
                    ForEach(passages) { passage in
                        let active = !editing || activeCursor.passageID == passage.id
                        if editing || !passage.isEmpty {
                            VStack(spacing: 6) {
                                ForEach(passage.blocks) { block in
                                    content(block, in: passage, width: max(1, width - 2 * inset), bodySize: bodySize)
                                        .id(block.id)
                                }
                                if !passage.isEmpty {
                                    stamp(passage.id)
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                }
                            }
                            .opacity(active ? 1 : 0.62)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: active)
                        }
                    }
                }
                .padding(.horizontal, inset)
                .padding(.top, max(14, width * (0.046 + breathingRoom * 0.035)))
                .padding(.bottom, editing ? 28 : 52)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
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

    @ViewBuilder private func content(_ block: DiaryBlock, in passage: Passage, width: CGFloat,
                                      bodySize: CGFloat) -> some View {
        if block.kind == .text {
            if !block.text.isEmpty || (editing && (passage.isEmpty || cursor.blockID == block.id)) {
                input(block, in: passage, cursor: cursor, bodySize: bodySize)
            }
        } else if let index = passage.blocks.firstIndex(where: { $0.id == block.id }) {
            VStack(spacing: 6) {
                AttachmentBlock(block: block,
                                previous: passage.neighbor(of: index, direction: -1).map { passage.blocks[$0] },
                                next: passage.neighbor(of: index, direction: 1).map { passage.blocks[$0] },
                                width: width, editing: editing, vault: media, playback: playback) {
                    shelf = nil
                    captionCursor.focus(passage: passage.id, block: block.id)
                } viewImage: { file in
                    activeCursor.dismiss()
                    playback.stop()
                    preview = Preview(file: file, drawing: block.kind == .drawing)
                } change: { command in
                    guard editing, let current = passages.firstIndex(where: { $0.id == passage.id }) else { return }
                    captionCursor.dismiss()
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
                if block.kind == .photo && (!block.caption.isEmpty ||
                    (editing && captioning && captionCursor.blockID == block.id)) {
                    input(block, in: passage, cursor: captionCursor, bodySize: bodySize)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func input(_ block: DiaryBlock, in passage: Passage, cursor: InkCursor, bodySize: CGFloat) -> some View {
        InkEditor(block: block, passageID: passage.id, editing: editing,
                  requested: cursor.wantsFocus == block.id, cursor: cursor, bodySize: bodySize) { updated in
            guard editing, let index = passages.firstIndex(where: { $0.id == passage.id }) else { return }
            passages[index].replaceText(updated, at: Date())
        }
    }

    @ViewBuilder private func toolbar(width: CGFloat) -> some View {
        if photos.isEmpty {
            DiaryWritingTools(add: { toggle(.media) },
                              format: { toggle(.formatting) },
                              dismissKeyboard: keyboard,
                              keyboardPresented: activeCursor.keyboardOpen || shelf != nil, captioning: captioning)
                .padding(.horizontal, max(16, width * 0.06))
                .padding(.vertical, 6)
        } else {
            HStack {
                ProgressView(value: Double(batch?.completed ?? 0), total: Double(photos.count))
                    .tint(Color(uiColor: InkTone.gold.color))
                    .accessibilityLabel("正在保存照片")
                Button { finishImport() } label: {
                    JournalGlyph.close
                }
                .buttonStyle(JournalButtonStyle())
                .accessibilityLabel("停止导入剩余照片")
                .accessibilityIdentifier("editor.stopImport")
            }
            .padding(.horizontal, width * 0.107)
            .frame(height: 56)
        }
        if let shelf {
            Group {
                switch shelf {
                case .formatting:
                    InkPalette(style: cursor.style) { cursor.editor?.apply($0) }
                case .media:
                    HStack(spacing: 2) {
                        mediaButton("照片", .photo, "editor.photo") { picking = true }
                        mediaButton("录音", .sound, "editor.audio") { recording = true }
                        mediaButton("手绘", .nib, "editor.sketch") { drawing = true }
                    }
                    .padding(10)
                }
            }
            .modifier(WritingGlass(shape: RoundedRectangle(cornerRadius: 28, style: .continuous)))
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
            .transition(.opacity)
        }
    }

    private func mediaButton(_ label: String, _ glyph: JournalGlyph, _ id: String, action: @escaping () -> Void) -> some View {
        Button {
            playback.stop()
            if let passageID = cursor.passageID, let blockID = cursor.blockID {
                let selection = cursor.editor?.selection
                insertion = InsertionPoint(passageID: passageID, blockID: blockID,
                                           offset: selection.map(NSMaxRange) ?? Int.max)
                shelf = nil
                action()
            }
        } label: {
            VStack(spacing: 6) {
                glyph
                Text(label).font(.system(size: 12, design: .serif))
            }
            .foregroundStyle(.primary.opacity(0.82))
            .frame(maxWidth: .infinity, minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func focusLast() {
        guard let last = passages.last, let block = last.blocks.last(where: { $0.kind == .text }) else { return }
        cursor.focus(passage: last.id, block: block.id)
    }

    private func toggle(_ panel: Shelf) {
        guard photos.isEmpty else { return }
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
        if cursor.keyboardOpen || shelf != nil {
            cursor.dismiss()
            shelf = nil
        } else if let block = cursor.blockID, let passage = cursor.passageID {
            cursor.focus(passage: passage, block: block)
        } else {
            focusLast()
        }
    }

    private func markMedia(_ time: Date) {
        if let id = insertion?.passageID { markStart(id, time) }
    }

    private func importPhotos(_ items: [PhotosPickerItem], began: Date) async {
        guard editing, let anchor = insertion else { finishImport(); return }
        if batch == nil {
            markMedia(began)
            batch = PhotoImport(anchor: anchor, began: began)
        }
        guard let current = batch else { return }
        for offset in items.indices.dropFirst(current.completed) {
            guard !Task.isCancelled, batch?.id == current.id else { return }
            var file: MediaFile?
            if let bytes = try? await items[offset].loadTransferable(type: Data.self) {
                guard !Task.isCancelled else { return }
                file = try? await DiaryImages.store(bytes, in: media)
            }
            // A completed write can race suspension or the user stopping the picker.
            // Only the first completion for this slot may enter the live draft.
            guard batch?.id == current.id, batch?.completed == offset,
                  let index = passages.firstIndex(where: { $0.id == anchor.passageID }) else {
                if let file { try? FileManager.default.removeItem(at: media.url(for: file)) }
                continue
            }
            if Task.isCancelled && file == nil { return }
            batch?.append(file, to: &passages[index])
        }
        guard !Task.isCancelled, batch?.id == current.id else { return }
        importFailed = batch?.failed == true
        finishImport()
    }

    private func finishImport() {
        discardMark()
        if let anchor = insertion {
            cursor.focus(passage: anchor.passageID, block: batch?.tailID ?? anchor.blockID,
                         fromStart: batch?.tailID != nil)
        }
        batch = nil
        insertion = nil
        photos = []
    }

    private func insert(_ kind: DiaryBlock.Kind, files: [MediaFile], began: Date) {
        guard editing, let anchor = insertion,
              let index = passages.firstIndex(where: { $0.id == anchor.passageID }) else { return }
        let block = DiaryBlock(kind: kind, assets: files)
        if let tail = passages[index].insert(block, at: anchor, began: began) {
            cursor.focus(passage: anchor.passageID, block: tail, fromStart: true)
        }
        insertion = nil
    }
}
