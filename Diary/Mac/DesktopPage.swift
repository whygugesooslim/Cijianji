import DiaryDomain
import SwiftUI

/// Each page keeps its own ScrollView. Narrowing the window changes their
/// placement, not the identity of the text views, the selection or marked text.
struct DesktopSpread: View {
    @Bindable var book: DesktopBook
    let store: JournalStore
    let entry: JournalEntry
    let active: Bool
    var preview = false
    @Environment(\.accessibilityReduceMotion) private var quiet

    var body: some View {
        GeometryReader { geometry in
            let paired = !preview && book.comparing && book.desk == nil
            let size = DesktopPaper.viewport(geometry.size, paired: paired)
            let split = paired && size.width < geometry.size.width
            let other = paired && book.showingReference && !split
            ZStack(alignment: .leading) {
                if paired, let reference = book.reference {
                    DesktopPage(book: book, store: store, entry: reference, size: size,
                                role: .reference, active: active && (split || other), keepPhotos: active)
                        .frame(width: size.width, height: size.height)
                        .opacity(split || other ? 1 : 0)
                        .accessibilityHidden(!split && !other)
                        .allowsHitTesting(split || other)
                }
                DesktopPage(book: book, store: store, entry: entry, size: size,
                            role: preview ? .preview : .primary, active: active && !other, keepPhotos: active && paired)
                    .frame(width: size.width, height: size.height)
                    .opacity(other ? 0 : 1)
                    .accessibilityHidden(other)
                    .allowsHitTesting(!other && !preview)
                    .offset(x: split ? size.width : 0)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .onChange(of: split, initial: true) { _, value in book.spreadIsSplit = value }
            .overlay(alignment: .bottom) {
                if paired && !split, let reference = book.reference {
                    Button {
                        book.showingReference.toggle()
                    } label: {
                        Text((other ? entry.day : reference.day).description.replacingOccurrences(of: "-", with: " · "))
                            .font(.custom("Georgia", size: 13)).padding(.horizontal, 18).padding(.vertical, 10)
                            .modifier(WritingGlass(shape: Capsule()))
                    }
                    .buttonStyle(.plain).frame(height: DesktopPaper.pageSwitchHeight, alignment: .top).help("切换两页")
                }
            }
            .animation(quiet ? nil : .easeInOut(duration: 0.24), value: other)
        }
    }
}

struct DesktopPage: View {
    enum Role { case primary, reference, preview }
    @Bindable var book: DesktopBook
    let store: JournalStore
    let entry: JournalEntry
    let size: CGSize
    let role: Role
    let active: Bool
    var keepPhotos = false
    var hit: DesktopSearchPreview?
    @State private var palette = false
    @State private var expanded: UUID?
    @State private var changing: Passage?
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var quiet
    @Environment(\.displayScale) private var scale
    @AppStorage(JournalFace.preference) private var face = JournalFace.defaultFace.rawValue

    private var writing: Bool { role == .primary && book.editing }
    private var secondary: Bool {
        if let hit { return hit.late }
        let selected = right ? book.late : (role == .reference && book.referenceLate)
        return !writing && entry.readingPage(late: selected).late
    }
    private var parts: [Passage] {
        if let hit { return [hit.passage] }
        if writing { return book.passages }
        let original = secondary ? entry.late : entry.passages
        let onlyText = right ? book.desk == nil && book.textOnly : role == .reference && book.textReference
        return onlyText ? original.map(\.textForReading) : original
    }
    private var side: CGFloat { max(27, min(78, size.width * 0.072)) }
    private var right: Bool { role == .primary }

    var body: some View {
        let paper = DesktopPaper(day: entry.day, page: writing ? .writing : secondary ? .additional : .original,
                                 size: size, scale: scale, face: JournalFace(rawValue: face) ?? .defaultFace)
        let measure = paper.measure(search: hit != nil)
        let prepared = right ? book.firstScreen : role == .reference ? book.referenceImages : nil
        let images = prepared?.paper == paper ? prepared : nil
        VStack(spacing: 0) {
            if hit == nil {
                heading
                    .padding(.horizontal, side)
                    .padding(.top, size.height > 530 ? 24 : 16)
                    .frame(height: paper.header)
                    .onHover { hovering = $0 }
                    .disabled(book.busy || (writing && !active))
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        if secondary {
                            Text(entry.additionalTitle).font(.callout).foregroundStyle(WritingInk.gold)
                                .padding(.bottom, DesktopPaper.subtitleGap)
                        }
                        ForEach(parts) { part in
                            passage(part, measure: measure, images: images)
                        }
                        if right, book.desk == nil, !writing, let origin = book.anniversary {
                            ScrollView(.horizontal) {
                                HStack(spacing: 18) {
                                    ForEach(book.readingDays, id: \.self) { day in
                                        Button(String(day.year)) { book.read(day, in: store, anniversary: origin) }
                                            .foregroundStyle(day == entry.day ? WritingInk.gold : WritingInk.mist)
                                            .disabled(day == entry.day)
                                    }
                                }.font(.custom("Georgia", size: 16)).buttonStyle(.plain)
                            }
                            .defaultScrollAnchor(.center, for: .alignment)
                            .frame(width: measure.text).padding(.vertical, 20)
                        }
                        if writing {
                            Color.clear.frame(height: paper.writingSpace)
                                .contentShape(Rectangle())
                                .onTapGesture { book.focusBlock = book.passages.last?.blocks.last?.id }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, hit == nil ? paper.inset : 9)
                    .padding(.bottom, DesktopPaper.footer)
                    .scrollTargetLayout()
                }
                .scrollIndicators(.never)
                .defaultScrollAnchor(writing ? .bottom : .top, for: .initialOffset)
                .id(entry.day.description + (writing ? "-writing" : secondary ? "-late" : ""))
                .onChange(of: book.focusBlock, initial: true) { _, id in
                    if writing, let id { reader.scrollTo(id, anchor: .center) }
                }
                .onAppear {
                    if let hit, hit.location {
                        expanded = hit.passage.id
                        reader.scrollTo(hit.passage.id)
                    }
                }
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0),
                                           .init(color: .black, location: hit == nil ? 0.038 : min(0.038, 9 / max(1, size.height))),
                                           .init(color: .black, location: 0.948), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .sheet(item: $changing) { part in
            DesktopPlace(book: book, part: part)
        }
        .onChange(of: active) { _, visible in if !visible { changing = nil; palette = false } }
        .animation(quiet ? nil : .easeOut(duration: 0.22), value: book.typing)
    }

    private var calendar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: String(format: "%04d · %02d", entry.day.year, entry.day.month))
                .font(.custom("Georgia", size: 12)).tracking(1.7).opacity(0.74)
            Text(verbatim: String(format: "%02d", entry.day.number))
                .font(.custom("Georgia", size: size.height < 540 ? 36 : 50))
        }.fixedSize().contentShape(Rectangle())
    }

    private var heading: some View {
        HStack(spacing: 10) {
            if writing && book.desk == nil {
                Menu {
                    let window = WritingWindow()
                    if window.includes(entry.day) {
                        Button(entry.day == window.today ? "写昨天" : "写今天") { book.run { try await book.changeDay() } }
                    }
                    if !entry.isEmpty || parts.contains(where: { !$0.isEmpty }) {
                        Button("删除整篇", role: .destructive) { book.requestRemoval(discard: false) }
                    }
                } label: { calendar.accessibilityElement(children: .combine) }
                // The borderless pop-up extracts only the first Text of the date.
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("书写日期 " + entry.day.description)
            } else {
                calendar.accessibilityLabel(entry.day.description)
            }
            if role == .reference {
                symbol("pin.slash", "取消并读") { book.unpin() }
            } else if right && book.desk == nil && !writing && !book.comparing {
                symbol("pin", "留作参照") { book.pin(entry.day, in: store) }
            }
            Spacer(minLength: 3)
            if writing {
                tools
                if book.desk != nil {
                    Button { book.run { try await book.finish() } } label: { JournalGlyph.check }
                        .buttonStyle(JournalButtonStyle()).accessibilityLabel("完成书写")
                        .help("完成书写 ⌘↩")
                } else {
                    DiaryFinishButton(isWriting: true, action: { book.run { try await book.finish() } },
                                      seal: { book.run { try await book.finish(sealing: true) } })
                        .help("完成书写 ⌘↩　长按满圈封存")
                }
            } else if book.desk != nil, let library = book.library {
                if entry.editable(in: WritingWindow()) {
                    DiaryFinishButton(isWriting: false, action: {
                        book.compose(in: library, day: entry.day, locked: true)
                    }, seal: {}).help("继续书写")
                }
                symbol("xmark", "结束本次书写") { book.run { try await book.commitForClose() } }
                    .keyboardShortcut(.cancelAction)
            } else if role != .preview {
                if !entry.late.isEmpty && !entry.passages.isEmpty {
                    symbol(secondary ? "book" : "clock.arrow.circlepath", secondary ? "回看原文" : entry.additionalTitle) {
                        book.switchPage(reference: role == .reference)
                    }
                }
                if right {
                    if !secondary, !book.textOnly, entry.editable(in: WritingWindow()), let library = book.library {
                        DiaryFinishButton(isWriting: false, action: { book.compose(in: library, day: entry.day) }, seal: {})
                            .help("继续书写")
                    } else if entry.sealedAt != nil {
                        JournalGlyph.sealed.frame(width: 18, height: 18).opacity(0.42).accessibilityLabel("已封存")
                    }
                    symbol("xmark", book.fromSearch ? "回到检索" : "回到星空") { book.home() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    private func symbol(_ name: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 14, weight: .light))
                .frame(width: 32, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(hovering ? 0.9 : 0.55)
        .accessibilityLabel(title).help(title)
    }

    private var tools: some View {
        HStack(spacing: 6) {
            Menu {
                Button("加入照片", systemImage: "photo") { book.choosePhotos() }
                Button("录音", systemImage: "mic") { book.present(.audio) }
                Button("手绘", systemImage: "scribble") { book.present(.drawing) }
            } label: {
                JournalGlyph.add.frame(width: 19, height: 19)
                    .frame(width: 32, height: 36).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("插入照片、录音或手绘").help("插入照片、录音或手绘")
            .disabled(!book.canInsertMedia)
            Button { palette.toggle() } label: { JournalGlyph.type.frame(width: 21, height: 21).frame(width: 32, height: 36) }
                .buttonStyle(.plain).accessibilityLabel("文字格式").help("文字格式")
                .popover(isPresented: $palette) {
                    if let editor = book.editor {
                        InkPalette(style: editor.ink) { editor.apply($0) }.padding(16)
                    }
                }
        }
        .opacity(hovering || palette ? 0.96 : (book.typing ? 0 : 0.48))
    }

    private func passage(_ part: Passage, measure: PaperMeasure, images: DesktopFirstScreen?) -> some View {
        VStack(spacing: 0) {
            ForEach(part.blocks) { block in
                if block.kind == .text {
                    if writing || !block.isEmpty {
                        DesktopInk(book: book, passage: part.id, block: block, editing: writing, active: active, preview: hit)
                            .frame(width: measure.text, alignment: .leading)
                            .overlay(alignment: .topLeading) {
                                if writing && part.isEmpty && parts.allSatisfy(\.isEmpty) {
                                    let size = InkParagraph.body.size * JournalTypography.pageScale
                                    Text("此刻……").font(Font(JournalFace.current.font(size)))
                                        .opacity(0.44).padding(.leading, 2 * size).padding(.top, 6).allowsHitTesting(false)
                                }
                            }
                            .id(block.id)
                    }
                } else {
                    let caption = block.supportsCaption && (writing || !block.text.isEmpty)
                    let audio = block.kind == .audio
                    DesktopAttachment(block: block, measure: measure, media: store.media, editing: writing,
                                      firstScreen: images, active: active, keepPhotos: keepPhotos,
                                      prefetchPhotos: role != .preview && book.library?.limited == false)
                        .environment(\.writingImageFailures, writing ? book.session?.imageFailures : nil)
                        .frame(width: audio ? measure.single : measure.text)
                        .padding(.top, audio ? 7 : 16)
                        .padding(.bottom, audio ? 0 : caption ? 6 : 10)
                        .contextMenu { if writing { mediaActions(part, block) } }
                    if caption {
                        DesktopInk(book: book, passage: part.id, block: block, editing: writing, active: active, preview: hit)
                            .frame(width: measure.text).padding(.bottom, 7).id(block.id)
                    }
                }
            }
            if !part.isEmpty && !part.signature.isEmpty {
                Button {
                    if writing { changing = part }
                    else { expanded = expanded == part.id ? nil : part.id }
                } label: {
                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 5) {
                            Text(JournalTypography.stamp(part.signature))
                            if part.displayPlace != nil { Circle().fill(WritingInk.gold).frame(width: 3, height: 3) }
                        }
                        Text(JournalTypography.stamp(part.displayPlace ?? " ")).lineLimit(1)
                            .opacity(expanded == part.id ? 1 : 0)
                    }
                }
                .buttonStyle(.plain).disabled(!writing && part.displayPlace == nil)
                .padding(.top, 16).padding(.bottom, 22)
                .frame(width: measure.text, alignment: .trailing)
                .help(writing ? "修改地点或移动这次落笔" : part.displayPlace ?? "")
                .id(part.id)
            }
        }
    }

    @ViewBuilder private func mediaActions(_ part: Passage, _ block: DiaryBlock) -> some View {
        if let index = part.blocks.firstIndex(where: { $0.id == block.id }) {
            if part.neighbor(of: index, direction: -1) != nil {
                Button("向前移") { book.arrange(part.id, block, .move(-1)) }
            }
            if part.neighbor(of: index, direction: 1) != nil {
                Button("向后移") { book.arrange(part.id, block, .move(1)) }
            }
            if block.kind == .photo {
                if block.assets.count > 1 {
                    Button("分开照片") { book.arrange(part.id, block, .separatePhotos) }
                }
                if let prior = part.neighbor(of: index, direction: -1), part.blocks[prior].kind == .photo {
                    Button("与前面的照片合排") { book.arrange(part.id, block, .joinPrevious) }
                }
            }
            Button("在上方写字") { book.arrange(part.id, block, .insertText(after: false)) }
            Button("在下方写字") { book.arrange(part.id, block, .insertText(after: true)) }
            Divider()
            ForEach(Array(block.assets.enumerated()), id: \.element.id) { i, file in
                if block.assets.count > 1 {
                    Menu("第 \(i + 1) 张照片") {
                        if i > 0 { Button("前移") { book.arrange(part.id, block, .movePhoto(file.id, -1)) } }
                        if i + 1 < block.assets.count { Button("后移") { book.arrange(part.id, block, .movePhoto(file.id, 1)) } }
                        Button("移除", role: .destructive) { book.arrange(part.id, block, .remove(file.id)) }
                    }
                } else {
                    Button("移除", role: .destructive) { book.arrange(part.id, block, .remove(file.id)) }
                }
            }
        }
    }
}
