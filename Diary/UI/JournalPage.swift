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
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
                .defaultScrollAnchor(selected == nil ? .trailing : .center, for: .alignment)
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

struct JournalPage: View {
    let book: Notebook
    let day: Day
    let reading: [Passage]?
    let years: [Day]
    var review: (() -> Void)? = nil
    @State private var importing = false
    @State private var selected: Passage?
    @State private var deleting = false
    @State private var sealed = false
    @GestureState(resetTransaction: Transaction(animation: .smooth(duration: 0.23)))
    private var pull: CGFloat = 0
    @State private var release: (day: Day, offset: CGFloat)?
    @State private var direction: CGFloat = -1
    @State private var seekBounds: [CGRect] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    private static let ivory = Color(uiColor: WritingInk.pair(0x302e2a, 0.99, 0.97, 0.91))
    private var writing: Bool { book.writing }

    var body: some View {
        GeometryReader { bounds in
            let room = min(1, max(0, (bounds.size.height - 330) / 96))
            let layout = "\(day)-\(writing)-\(book.showingLate)"
            VStack(spacing: 0) {
                header(room: room)
                    .padding(.leading, min(72, max(20, bounds.size.width * 0.107)))
                    .padding(.trailing, max(20, bounds.size.width * 0.075))
                    .padding(.top, 1 + 10 * room)
                    .disabled(importing || (writing && book.busy))
                    .allowsHitTesting(!book.busy)
                composition
                    .environment(\.firstScreenImages, book.firstScreen)
                    .id(layout)
                    .transition(.identity)
                    .disabled(book.busy)
                    .simultaneousGesture(pageSwipe, isEnabled: !writing && !importing)
            }
            .offset(x: pageOffset)
            .id(day)
            .transition(pageTransition(width: bounds.size.width))
            .animation(writing || reduceMotion ? nil : .easeInOut(duration: 0.24), value: day)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if years.count > 1 {
                RevisitYears(days: years, selected: day) { target in
                    guard !book.busy, !book.returning, !importing, let revisit = book.revisit else { return }
                    if release != nil {
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) { release = nil }
                    }
                    if target == day { book.cancelRead(); return }
                    direction = target < day ? -1 : 1
                    book.requestRead(target, revisit: revisit)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 4)
            }
        }
        .onChange(of: day) { release = nil }
        .onPreferenceChange(AudioSeekBounds.self) { seekBounds = $0 }
        .onPreferenceChange(ComposerBusyKey.self) { importing = $0 }
        .onChange(of: book.sealCount) { _, _ in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.28)) { sealed = true }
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

    private var composition: some View {
        let ticket = book.session?.id
        let visible = reading ?? book.visible
        return DiaryComposer(passages: Binding(
            get: { ticket != nil && ticket == book.session?.id ? book.visible : visible },
            set: { if let ticket, ticket == book.session?.id { book.replace($0) } }),
            editing: writing, media: book.store.media,
            markStart: { book.markStart($0, at: $1) }, discardMark: book.discardMark) { id in
                guard let part = visible.first(where: { $0.id == id }) else { return AnyView(EmptyView()) }
                return AnyView(Stamp(part: part, editing: writing) { selected = part })
            }
    }

    private func header(room: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 6) {
            if let review {
                Button(action: review) { calendar(room: room) }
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
                } label: { calendar(room: room) }
                // Keep the system menu's lift animation local to the date.
                .compositingGroup()
                .buttonStyle(.plain)
                .accessibilityLabel("书写日期 \(day.description)")
                .accessibilityIdentifier("entry.date")
            } else {
                calendar(room: room)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("日记 \(day.description)")
                    .accessibilityIdentifier("reader.date")
            }
            Spacer(minLength: 0)
            if !writing, book.page?.late.isEmpty == false {
                Button { book.requestRead(day, late: !book.showingLate, revisit: book.revisit) } label: {
                    (book.showingLate ? JournalGlyph.book : JournalGlyph.history).scaleEffect(0.88)
                }
                .buttonStyle(JournalButtonStyle())
                .accessibilityLabel(book.showingLate ? "回到封存原文" : "查看另存的落笔")
                .accessibilityIdentifier("reader.late")
            }
            if writing || book.editable {
                DiaryFinishButton(isWriting: writing, action: {
                    if writing { book.perform { try await book.finish() } }
                    else { book.perform { try await book.start(day) } }
                }, seal: {
                    // Never seal unseen passages. First show the entire day.
                    if let review { review() }
                    else { book.perform { try await book.finish(sealing: true) } }
                })
                .id(writing ? day : nil)
            } else if book.page?.sealedAt != nil {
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
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.7)) { sealed = false }
                        }
                    }
            }
            if !writing {
                Button { book.requestClose() } label: {
                    JournalGlyph.close
                }
                .buttonStyle(JournalButtonStyle(resting: 0.62, disc: false))
                .accessibilityLabel(book.revisit?.source == .search ? "返回检索" : "回到首页")
                .accessibilityIdentifier("reader.close")
                .allowsHitTesting(!book.returning)
            }
        }
        .padding(.bottom, 7 * room)
    }

    private func calendar(room: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 1 + 5 * room) {
            HStack(spacing: 8) {
                Text(verbatim: String(format: "%04d · %02d", day.year, day.month))
                    .font(.custom("Georgia", size: 12)).tracking(2.8)
                if writing && book.otherAvailable {
                    Image(systemName: "chevron.down").font(.system(size: 8)).opacity(0.54)
                }
                if book.showingLate {
                    Text(book.page?.additionalTitle ?? "").font(.caption2)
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

    // Hold the departing page at the finger's last position while its
    // neighbour loads. Only cancelled and end-of-list pulls spring back.
    private var pageOffset: CGFloat {
        if let release, release.day == day { return release.offset }
        return pull
    }

    private func pageTransition(width: CGFloat) -> AnyTransition {
        // A page first mounted for writing can leave as a reader. Keep the
        // transition on that identity and suppress only the editor's animation,
        // otherwise SwiftUI can drop the first outgoing page at once.
        guard !reduceMotion, width > 0 else { return .identity }
        let distance = direction * width - (release?.offset ?? pull)
        return .asymmetric(insertion: .offset(x: -distance), removal: .offset(x: distance))
    }

    private func pagePull(_ delta: CGSize) -> CGFloat {
        guard !reduceMotion else { return 0 }
        let dx = delta.width
        let travel = max(0, abs(dx) - max(12, abs(delta.height) * 2))
        let edge = day == (dx < 0 ? book.readingDays.last : book.readingDays.first)
        return (dx < 0 ? -1 : 1) * (edge ? 9 : 26) * tanh(travel / 145)
    }

    // Match the origin, even when the finger leaves a waveform before lifting.
    private func canTurn(_ value: DragGesture.Value) -> Bool {
        !book.busy && !book.returning && !writing && !importing && !seekBounds.contains { $0.contains(value.startLocation) }
    }

    private var pageSwipe: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($pull) { value, shift, _ in
                if canTurn(value) {
                    shift = pagePull(value.translation)
                    let dx = value.translation.width
                    if abs(dx) > 18 && abs(dx) > abs(value.translation.height) * 1.5 {
                        book.prioritizeNeighbor(older: dx < 0)
                    }
                }
            }
            .onChanged { value in
                let x = value.translation.width
                if canTurn(value), abs(x) > 12, abs(x) > abs(value.translation.height) {
                    if release?.day == day {
                        book.cancelRead()
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) { release = nil }
                    }
                    direction = x < 0 ? -1 : 1
                }
            }
            .onEnded { value in
                defer { book.endPrioritizing() }
                let dx = value.translation.width
                guard abs(dx) > max(65, abs(value.translation.height) * 2), canTurn(value) else { return }
                if let review { review(); return }
                guard let destination = book.neighbor(of: day, older: dx < 0) else { return }
                release = (day, pagePull(value.translation))
                book.requestRead(destination, revisit: book.revisit) {
                    if book.page?.day == day {
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.23)) { release = nil }
                    }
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
                    if part.place != nil {
                        Circle().fill(scheme == .light ? WritingInk.gold : Color(red: 1, green: 0.89, blue: 0.7))
                            .frame(width: 3.2, height: 3.2).shadow(color: .orange, radius: 3)
                    }
                }
                Text(JournalTypography.stamp(part.place ?? " ")).lineLimit(1).opacity(expanded ? 0.85 : 0)
            }
            .font(.custom("Georgia", size: 11, relativeTo: .caption2))
            .foregroundStyle(scheme == .light ? Color(red: 0.42, green: 0.33, blue: 0.24)
                                             : Color(red: 0.92, green: 0.86, blue: 0.75).opacity(0.74))
            .frame(minWidth: 115, minHeight: 36, alignment: .topTrailing)
            .padding(.top, 5).contentShape(Rectangle())
        }
        .buttonStyle(PaperTapStyle())
        .disabled(!editing && part.place == nil)
        .accessibilityLabel(part.signature + (expanded ? " " + (part.place ?? "") : ""))
        .accessibilityIdentifier(editing ? "entry.stamp" : "reader.stamp")
        .accessibilityHint(editing ? "修改地点或移动这次落笔" : part.place != nil ? "轻点展开或收起地点" : "")
    }
}
