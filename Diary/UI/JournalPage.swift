import DiaryDomain
import SwiftUI

/// A few years align to the right of the search label or to the centre of
/// the paper. Longer histories keep their full touch targets and scroll.
struct RevisitYears: View {
    let days: [Day]
    var selected: Day?
    var returningTo: Day?
    let select: (Day) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    @ScaledMetric(relativeTo: .callout) private var yearWidth: CGFloat = 58

    var body: some View {
        GeometryReader { bounds in
            // A resting edge should never cut through a digit. For longer lists
            // fit a whole number of years and settle on a full cell after a drag.
            let minimum = min(74, max(54, yearWidth)) + (selected == nil ? 0 : 8)
            let count = max(1, Int(bounds.size.width / minimum))
            let width = days.count >= count ? bounds.size.width / CGFloat(count) : minimum + 4
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(days, id: \.self) { day in
                            yearButton(day, width: min(width, bounds.size.width))
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
                .defaultScrollAnchor(selected != nil ? .center : (SkyPlatform.largeScreen ? .leading : .trailing),
                                     for: .alignment)
                .onChange(of: selected ?? returningTo, initial: true) { old, day in
                    guard days.count > count, let day, let index = days.firstIndex(of: day) else { return }
                    let first = min(max(0, index - count / 2), days.count - count)
                    withAnimation(reduced || old == day ? nil : .easeInOut(duration: 0.24)) {
                        proxy.scrollTo(days[first], anchor: .leading)
                    }
                }
            }
            .id(count)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(height: 44)
    }

    private func yearButton(_ day: Day, width: CGFloat) -> some View {
        let active = selected == day
        return Button { select(day) } label: {
            Text(verbatim: String(day.year))
                .font(.custom("Georgia", size: 16, relativeTo: .callout))
                .tracking(0.8).lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: width, height: 44)
                .foregroundStyle(active ? WritingInk.moon : WritingInk.gold)
                .overlay(alignment: .bottom) {
                    if active { Circle().fill(WritingInk.gold).frame(width: 3, height: 3).padding(.bottom, 4) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.description)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier((selected == nil ? "search.year." : "reader.year.") + String(day.year))
    }
}

/// Only the translation reads the per-frame position. The text, media and
/// vertical scroll views retain their identities when the neighbour takes over.
private struct PaperTravel: ViewModifier {
    let turn: ReaderTurn

    func body(content: Content) -> some View {
        content.offset(x: turn.offset)
    }
}

extension PaperMeasure {
    struct Header {
        let room: CGFloat
        let top: CGFloat
        let bottom: CGFloat
        let overlap: CGFloat

        init(width: CGFloat, height: CGFloat, paired: Bool, late: Bool, pad: Bool, canOverlap: Bool) {
            // Keep the date still above a docked keyboard when its suggestion row changes.
            room = pad ? min(1, max(0, (height - 264) / 80)) : min(1, max(0, (height - 330) / 96))
            let extra = pad ? min(9, max(0, width - 830) * 0.04) : 0
            top = pad && width < 420 && !paired ? 48 : 1 + (10 + extra) * room
            bottom = 7 * room
            overlap = pad && canOverlap ? PaperMeasure.headerOverlap(width: width, late: late, room: room) : 0
        }
    }

    // Use the controls' minimum height. Larger date type can reduce the visible
    // area, but must never expose a row we did not prepare.
    @MainActor static func contentViewport(_ available: CGSize, paired: Bool, late: Bool,
                                          reference: Bool = false, pad: Bool = SkyPlatform.largeScreen) -> CGSize {
        let paper = viewport(available, paired: paired)
        let header = Header(width: paper.width, height: available.height, paired: paired,
                            late: late, pad: pad, canOverlap: !reference)
        let reserved = switchInset(in: available, paired: paired)
            + max(0, header.top + 44 + header.bottom - header.overlap)
        return CGSize(width: paper.width, height: max(1, paper.height - reserved))
    }
}

struct JournalPage: View {
    let book: Notebook
    let day: Day
    let reading: [Passage]?
    let years: [Day]
    var review: (() -> Void)? = nil
    @State private var importing = false
    @State private var selected: Passage?
    @State private var deleting = false
    @State private var sealedDay: Day?
    @State private(set) var turn = ReaderTurn()
    @GestureState private var dragging = false
    @State private var horizontal: Bool?
    @Environment(\.scenePhase) private var phase
    @Environment(PrivacyLock.self) private var lock: PrivacyLock?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    private static let ivory = Color(uiColor: WritingInk.pair(0x302e2a, 0.99, 0.97, 0.91))
    private var writing: Bool { book.writing }

    private struct Paper: Identifiable {
        let id: Day
        let entry: JournalEntry?
        let text: [Passage]?
        let late: Bool
        let images: FirstScreenImages?
        var preview: DiaryComposer.ReadingLayout?
    }

    private var papers: [Paper] {
        let current = Paper(id: day, entry: book.page, text: reading, late: book.showingLate, images: book.firstScreen)
        guard !writing, let next = turn.incoming, next.entry.day != day else { return [current] }
        return [current, Paper(id: next.entry.day, entry: next.entry, text: next.layout.grouped,
                               late: next.late, images: next.images, preview: next.layout)]
    }

    var body: some View {
        GeometryReader { bounds in
            if SkyPlatform.largeScreen {
                let other = book.reference.flatMap { $0.day == day ? nil : $0 }
                @Bindable var book = book
                PadSpread(size: bounds.size, day: day, other: other?.day, turned: $book.showingReference) { width in
                    primary(width: width, height: bounds.size.height)
                } reference: { width in
                    if let other { reference(other, width: width, height: bounds.size.height) }
                }
            } else {
                primary(width: bounds.size.width, height: bounds.size.height)
            }
        }
        .onChange(of: dragging) { _, down in
            if !down, horizontal != nil { horizontal = nil; turn.end(velocity: 0, cancelled: true) }
        }
        .onChange(of: phase != .active || lock?.covered == true) { _, covered in if covered { resetTurn() } }
        .onChange(of: writing || book.returning) { resetTurn() }
        .onChange(of: reduceMotion) { resetTurn() }
        .onDisappear { resetTurn() }
        .onPreferenceChange(AudioSeekBounds.self) { turn.seekBounds = $0 }
        .onPreferenceChange(ComposerBusyKey.self) { importing = $0 }
        .onChange(of: book.sealCount) { _, _ in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.28)) { sealedDay = day }
        }
        .sheet(item: $selected) { passage in
            VStack(spacing: 0) {
                DrawerHandle()
                StampEditor(book: book, passage: passage)
            }
            .background { if scheme == .light { WritingInk.paper.ignoresSafeArea() } }
            .presentationDragIndicator(.hidden)
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("删除 \(day.description) 的整篇日记？", isPresented: $deleting, titleVisibility: .visible) {
            Button("删除整篇", role: .destructive) { book.perform { try await book.remove() } }
            Button("取消", role: .cancel) {}
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    private func primary(width: CGFloat, height: CGFloat) -> some View {
        return ZStack {
            ForEach(papers) { paper in
                let date = PaperMeasure.Header(width: width, height: height, paired: book.reference != nil,
                                               late: paper.late, pad: SkyPlatform.largeScreen, canOverlap: typeSize <= .large)
                VStack(spacing: -date.overlap) {
                    header(paper, room: date.room, width: width)
                        .padding(.leading, leading(width: width))
                        .padding(.trailing, max(20, width * 0.075))
                        .padding(.top, date.top)
                        .padding(.bottom, date.bottom)
                        .disabled(importing || (writing && book.busy))
                        .allowsHitTesting(!book.busy && (!turn.engaged || turn.waiting))
                        .modifier(PaperControls())
                        .zIndex(1)
                    composition(paper)
                        .environment(\.writingImageFailures, writing ? book.session?.imageFailures : nil)
                        .environment(\.firstScreenImages, paper.images)
                        .id("\(paper.id)-\(writing)-\(paper.late)-\(isTextOnly(paper))")
                        .transition(.identity)
                        .disabled(book.busy)
                        .allowsHitTesting(!turn.engaged)
                }
                .allowsHitTesting(paper.id == day)
                .accessibilityHidden(true, isEnabled: paper.id != day)
                .offset(x: -PageGlide.displacement(from: day, to: paper.id, width: width))
                .transition(.identity)
            }
        }
        .modifier(PaperTravel(turn: turn))
        .frame(width: width)
        .contentShape(Rectangle())
        .simultaneousGesture(pageSwipe(width: width), isEnabled: !writing && !importing)
        .onChange(of: width) { resetTurn() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if years.count > 1 {
                RevisitYears(days: years, selected: day) { target in
                    guard !book.busy, !book.returning, !importing, let revisit = book.revisit else { return }
                    if reduceMotion { book.requestRead(target, revisit: revisit) }
                    else { turn.select(target, in: book, from: day, width: width) }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 4)
            }
        }
    }

    private func leading(width: CGFloat) -> CGFloat {
        // The window controls float above a custom header, even when both
        // pages are visible. Keep the date clear of their touch target.
        if SkyPlatform.largeScreen && width >= 420 { return PaperMeasure.dateInset(width) }
        return min(72, max(20, width * 0.107))
    }

    private func reference(_ other: Notebook.Reference, width: CGFloat, height: CGFloat) -> some View {
        let paper = Paper(id: other.day, entry: nil, text: other.passages, late: other.late, images: book.referenceImages)
        let date = PaperMeasure.Header(width: width, height: height, paired: true, late: other.late,
                                       pad: true, canOverlap: false)
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                calendar(paper, room: date.room)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("参照 \(other.day.description)")
                    .accessibilityIdentifier("reference.date")
                PagePin(pinned: true, action: book.dropReference)
                Spacer(minLength: 0)
            }
            .padding(.leading, leading(width: width))
            .padding(.top, date.top)
            .padding(.bottom, date.bottom)
            .modifier(PaperControls())
            DiaryComposer(passages: .constant(other.passages), editing: false, book: book, isReference: true) { id in
                guard let part = other.passages.first(where: { $0.id == id }) else { return AnyView(EmptyView()) }
                return AnyView(Stamp(part: part, editing: false) {})
            }
            .environment(\.firstScreenImages, paper.images)
        }
    }

    private func isTextOnly(_ paper: Paper) -> Bool { paper.id == day && book.textReading != nil }

    private func composition(_ paper: Paper) -> some View {
        let ticket = book.session?.id
        let visible = paper.text ?? book.visible
        return DiaryComposer(passages: Binding(
            get: { ticket != nil && ticket == book.session?.id ? book.visible : visible },
            set: { if let ticket, ticket == book.session?.id { book.replace($0) } }),
            editing: writing, book: book, turnPreview: paper.preview) { id in
                guard let part = visible.first(where: { $0.id == id }) else { return AnyView(EmptyView()) }
                return AnyView(Stamp(part: part, editing: writing) { selected = part })
            }
    }

    private func header(_ paper: Paper, room: CGFloat, width: CGFloat) -> some View {
        let day = paper.id
        let sealed = sealedDay == day
        return HStack(alignment: .center, spacing: 6) {
            if let review {
                Button(action: review) { calendar(paper, room: room) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("回看整篇日记")
                    .accessibilityIdentifier("entry.review")
            } else if writing {
                Menu {
                    if book.otherAvailable {
                        let other = book.window.other(than: day)
                        Button(other == book.window.today ? "写今天" : "写昨天", systemImage: "calendar") {
                            book.perform { try await book.switchTo(other) }
                        }
                        .accessibilityIdentifier("entry.change")
                    }
                    if book.editable && (book.hasContent || book.session?.entry.isEmpty == false) {
                        Button("删除整篇", systemImage: "trash", role: .destructive) { deleting = true }
                            .accessibilityIdentifier("entry.delete")
                    }
                } label: { calendar(paper, room: room) }
                // Keep the system menu's lift animation local to the date.
                .compositingGroup()
                .buttonStyle(.plain)
                .accessibilityLabel("书写日期 \(day.description)")
                .accessibilityIdentifier("entry.date")
            } else if SkyPlatform.largeScreen && (width < 359 || (paper.late && width < 476)) {
                Menu {
                    Button("留作参照", systemImage: "pin", action: book.keepReference)
                        .accessibilityIdentifier("reader.pin")
                } label: { calendar(paper, room: room) }
                .buttonStyle(.plain)
                .accessibilityLabel("日记 \(day.description)")
                .accessibilityIdentifier("reader.date")
            } else {
                calendar(paper, room: room)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("日记 \(day.description)")
                    .accessibilityIdentifier("reader.date")
                if SkyPlatform.largeScreen {
                    PagePin(pinned: false, action: book.keepReference)
                }
            }
            Spacer(minLength: 0)
            if !writing, paper.entry?.late.isEmpty == false, paper.entry?.passages.isEmpty == false {
                Button { book.requestRead(day, late: !paper.late, revisit: book.revisit) } label: {
                    (paper.late ? JournalGlyph.book : JournalGlyph.history).scaleEffect(0.88)
                }
                .buttonStyle(JournalButtonStyle())
                .accessibilityLabel(paper.late ? "回到封存原文" : "查看另存的落笔")
                .accessibilityIdentifier("reader.late")
            }
            if isTextOnly(paper) {
                Button { book.requestRead(day, late: paper.late, revisit: book.revisit) } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 36, height: 44)
                }
                .buttonStyle(JournalButtonStyle())
                .accessibilityLabel("重新载入原件")
                .accessibilityIdentifier("reader.retry")
            } else if writing || paper.entry?.editable(in: book.window) == true {
                DiaryFinishButton(isWriting: writing, action: {
                    if writing { book.perform { try await book.finish() } }
                    else { book.perform { try await book.start(day) } }
                }, seal: {
                    // Never seal unseen passages. First show the entire day.
                    if let review { review() }
                    else { book.perform { try await book.finish(sealing: true) } }
                })
                .id(writing ? day : nil)
            } else if paper.entry?.sealedAt != nil {
                JournalGlyph.sealed
                    .scaleEffect(sealed && !reduceMotion ? 0.98 : 0.84)
                    .opacity(sealed ? 0.98 : 0.47)
                    .shadow(color: Color(red: 1, green: 0.85, blue: 0.62).opacity(sealed ? 0.52 : 0), radius: 7)
                    .frame(width: 36, height: 44)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("已封存")
                    .accessibilityIdentifier("reader.sealed")
                    .task(id: sealed) {
                        if sealed {
                            try? await Task.sleep(for: .seconds(1.15))
                            guard !Task.isCancelled, sealedDay == day else { return }
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.7)) { sealedDay = nil }
                        }
                    }
                    .onDisappear { if sealedDay == day { sealedDay = nil } }
            }
            if !writing {
                Button { book.requestClose() } label: {
                    JournalGlyph.close
                }
                .buttonStyle(JournalButtonStyle(resting: 0.62, disc: false))
                .accessibilityLabel(book.revisit?.source == .search ? "返回检索" :
                    book.skyOrigin?.fromMonth == true ? "返回月览" : "回到首页")
                .accessibilityIdentifier("reader.close")
                .allowsHitTesting(!book.returning)
            }
        }
    }

    private func calendar(_ paper: Paper, room: CGFloat) -> some View {
        let day = paper.id
        return VStack(alignment: .leading, spacing: 1 + 5 * room) {
            HStack(spacing: 8) {
                Text(verbatim: String(format: "%04d · %02d", day.year, day.month))
                    .font(.custom("Georgia", size: 12)).tracking(2.8)
                if writing && book.otherAvailable && day == self.day {
                    Image(systemName: "chevron.down").font(.system(size: 8)).opacity(0.54)
                }
                if paper.late {
                    Text(paper.entry?.additionalTitle ?? "另存").font(.caption2)
                }
            }
            .foregroundStyle(Self.ivory.opacity(0.71))
            Text(verbatim: String(day.number))
                .font(.custom("Georgia", size: 34 + 20 * room))
                .foregroundStyle(Self.ivory)
        }
        .fixedSize()
        .contentShape(Rectangle())
    }

    private func resetTurn() {
        // A cancelled contact still sends its original translation until lift.
        horizontal = dragging ? false : nil
        turn.reset()
    }

    // Lock the axis and the waveform hit test at the start. A long vertical
    // scroll cannot turn into a page swipe when a thumb curves towards an edge.
    private func pageSwipe(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 9, coordinateSpace: .global)
            .updating($dragging) { _, down, _ in down = true }
            .onChanged { value in
                let delta = value.translation
                if horizontal == nil {
                    horizontal = phase == .active && lock?.covered != true &&
                        abs(delta.width) > abs(delta.height) * 1.25 && !book.busy && !book.returning &&
                        (turn.engaged || !turn.seekBounds.contains { $0.contains(value.startLocation) })
                    if horizontal == true, review == nil {
                        turn.begin(book, day: day, width: width, reduceMotion: reduceMotion)
                    }
                }
                if horizontal == true { turn.move(delta.width) }
            }
            .onEnded { value in
                defer { horizontal = nil }
                guard horizontal == true else { return }
                let dx = value.translation.width
                let speed = value.velocity.width
                if let review {
                    if PageGlide.advances(dx, velocity: speed, width: width) { review() }
                } else {
                    turn.move(dx)
                    turn.end(velocity: speed)
                }
            }
    }
}

private struct Stamp: View {
    let part: Passage
    let editing: Bool
    let edit: () -> Void
    @State private var expanded = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button {
            if editing { edit() }
            else { withAnimation(.easeInOut(duration: 0.25)) { expanded.toggle() } }
        } label: {
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 6) {
                    Text(JournalTypography.stamp(part.signature)).tracking(0.3).lineLimit(1).minimumScaleFactor(0.78)
                    if part.displayPlace != nil {
                        Circle().fill(scheme == .light ? WritingInk.gold : Color(red: 1, green: 0.89, blue: 0.7))
                            .frame(width: 3.2, height: 3.2).shadow(color: .orange, radius: 3)
                    }
                }
                Text(JournalTypography.stamp(part.displayPlace ?? " ")).lineLimit(1).opacity(expanded ? 0.85 : 0)
            }
            .font(.custom("Georgia", size: 11, relativeTo: .caption2))
            .foregroundStyle(scheme == .light ? Color(red: 0.42, green: 0.33, blue: 0.24)
                                             : Color(red: 0.92, green: 0.86, blue: 0.75).opacity(0.74))
            .frame(minWidth: 115, minHeight: 36, alignment: .topTrailing)
            .padding(.top, 5).contentShape(Rectangle())
        }
        .buttonStyle(PaperTapStyle())
        .disabled(!editing && part.displayPlace == nil)
        .accessibilityLabel(expanded ? part.fullSignature : part.signature)
        .accessibilityIdentifier(editing ? "entry.stamp" : "reader.stamp")
        .accessibilityHint(editing ? "修改地点或移动这次落笔" : part.displayPlace != nil ? "轻点展开或收起地点" : "")
    }
}
