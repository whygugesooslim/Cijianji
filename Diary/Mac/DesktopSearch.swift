import DiaryDomain
import SwiftUI

struct DesktopSearch: View {
    let book: DesktopBook
    let store: JournalStore
    let revision: Int
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @State private var composing = false
    @State private var calendar = false
    @State private var matches: [Match] = []
    @State private var resolved: SearchRequest?
    @State private var failure: String?
    @State private var hover: Day?
    @State private var scroll = ScrollPosition(idType: Day.self)
    @State private var shown: (selection: Selection, entry: JournalEntry, preview: DesktopSearchPreview)?

    private struct Selection: Hashable {
        let query: SearchRequest
        let hit: Match
    }

    static func owns(_ editor: NSTextView) -> Bool {
        (editor.delegate as? NSTextField)?.delegate is SearchEntry.Coordinator
    }

    private var request: SearchRequest? {
        guard phase == .active, book.searching, !composing, book.library?.lock.covered != true,
              book.library?.revision == revision else { return nil }
        return SearchRequest(term: book.search, filter: book.filter, dates: book.searchDates,
                             revision: revision, access: store.media.session.openID)
    }
    private var current: Bool { resolved != nil && resolved == request }
    private var days: [Day] { book.library?.days ?? [] }

    var body: some View {
        GeometryReader { bounds in
            let size = bounds.size
            let wide = size.width >= 890
            let inset = min(88, max(22, size.width * 0.059))
            let span = min(1060, size.width - inset * 2)
            let column = floor(span * 0.36)
            let page = min(PaperMeasure.fullText, span - column - max(44, span * 0.065))
            let split = wide && !calendar && matches.first?.passageIndex != nil
            VStack(spacing: wide ? 19 : 8) {
                let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 8))
                layout {
                    field.padding(.trailing, wide ? 0 : 46)
                        .frame(width: wide ? column : nil)
                    if wide { Spacer(minLength: 18) }
                    filters.frame(maxWidth: wide ? min(390, span * 0.43) : 392)
                }
                .padding(.trailing, wide ? 58 : 0)
                .overlay(alignment: .topTrailing) {
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .light))
                            .foregroundStyle(WritingInk.moon.opacity(0.68))
                            .frame(width: 36, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("关闭检索").accessibilityIdentifier("search.close").help("关闭检索  Esc")
                }
                if calendar {
                    SearchDates(days: days, dates: book.searchDates, apply: apply)
                } else if let dates = book.searchDates {
                    HStack {
                        Button(SearchDates.title(dates)) { calendar = true }
                        Button { apply(nil) } label: { JournalGlyph.close.frame(width: 13, height: 13).padding(5) }
                            .accessibilityLabel("清除日期")
                    }.foregroundStyle(WritingInk.gold)
                }
                HStack(alignment: .top, spacing: 0) {
                    results(split: split)
                        .frame(maxWidth: split ? column : 760, maxHeight: .infinity, alignment: .top)
                    if split {
                        Spacer(minLength: 0)
                        preview.frame(width: page)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: hover) {
                    guard let request, request == resolved, let hover, hover != book.selectedResult else { return }
                    try? await Task.sleep(for: .milliseconds(135))
                    if !Task.isCancelled, request == self.request, current, self.hover == hover { book.selectedResult = hover }
                }
            }
            .frame(width: span)
            .padding(.top, min(46, max(25, size.height * 0.047)))
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(DesktopMediaButton()).focusEffectDisabled()
        .onChange(of: book.search.trimmingCharacters(in: .whitespacesAndNewlines)) { book.selectedResult = nil }
        .onChange(of: book.filter) { book.selectedResult = nil }
        .onChange(of: book.searchDates) { book.selectedResult = nil }
        .onChange(of: request) {
            hover = nil
            if book.searching { book.cancelOpening() }
        }
        .task(id: request) { await search() }
        .onKeyPress(keys: [.escape, .upArrow, .downArrow, .return]) { press in
            let responder = book.window?.firstResponder
            guard !composing, !(responder is NSTextView),
                  press.key == .escape || !(responder is NSDatePicker) else { return .ignored }
            key(press.key)
            return .handled
        }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .light))
                .foregroundStyle(WritingInk.moon.opacity(0.65))
            SearchEntry(book: book, composing: $composing, key: key)
                .frame(maxWidth: .infinity)
            if !book.search.isEmpty && !composing {
                Button { book.search = ""; book.searchFocus += 1 } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(WritingInk.moon.opacity(0.44))
                        .frame(width: 28, height: 36).contentShape(Rectangle())
                }.accessibilityLabel("清空检索词")
            }
        }
        .padding(.horizontal, 12).frame(height: 44)
        .overlay(alignment: .bottom) { SearchRule() }
    }

    private var filters: some View {
        HStack(spacing: 10) {
            GlassSegments(name: "按媒体筛选", options: MediaFilter.allCases, selected: book.filter,
                          underline: true, title: \.title) { book.filter = $0 }
            Button { calendar.toggle() } label: {
                Image(systemName: "calendar").font(.system(size: 17))
                    .foregroundStyle(calendar || book.searchDates != nil ? WritingInk.gold : WritingInk.moon.opacity(0.65))
                    .frame(width: 34, height: 34).contentShape(Rectangle())
            }
            .accessibilityIdentifier("search.dates").accessibilityLabel("按日期筛选").help("按日期筛选")
        }
    }

    private func apply(_ dates: ClosedRange<Day>?) {
        book.searchDates = dates
        calendar = false
        book.searchFocus += 1
    }

    private func close() {
        book.searching = false
    }

    private func open(_ match: Match) {
        guard current, matches.contains(match) else { return }
        hover = nil
        book.selectedResult = match.id
        if (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.shift) {
            book.pin(match.id, in: store, late: match.late)
        } else {
            book.read(match.id, in: store, late: match.late, anniversary: resolved?.empty == true ? Day(.now) : nil)
        }
    }

    private func key(_ key: KeyEquivalent) {
        if key == .escape { close(); return }
        guard current, !matches.isEmpty, !calendar || resolved?.empty != true else { return }
        let index = matches.firstIndex { $0.id == book.selectedResult }
        if key == .return {
            if let index { open(matches[index]) }
            else if book.selectedResult == nil { open(matches[0]) }
            return
        }
        let next = index.map { $0 + (key == .upArrow ? -1 : 1) } ?? 0
        let day = matches[min(matches.count - 1, max(0, next))].id
        hover = nil
        book.selectedResult = day
        withAnimation(reduced ? nil : .smooth(duration: 0.16)) { scroll.scrollTo(id: day) }
    }

    private var selection: Selection? {
        guard let request, request == resolved, let day = book.selectedResult,
              let hit = matches.first(where: { $0.id == day }), hit.passageIndex != nil else { return nil }
        return Selection(query: request, hit: hit)
    }

    private var preview: some View {
        let target = selection
        return GeometryReader { bounds in
            if let target, let shown, shown.selection == target {
                DesktopPage(book: book, store: store, entry: shown.entry, size: bounds.size,
                            role: .preview, active: current, hit: shown.preview)
                    .id(target)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("命中的落笔 " + target.hit.id.description)
                    .accessibilityIdentifier("search.preview")
                    .transition(.opacity)
            }
        }
        .privacySensitive()
        .task(id: target) {
            guard !Task.isCancelled else { return }
            guard let target else { shown = nil; return }
            guard shown?.selection != target else { return }
            guard let entry = try? await store.previewEntry(for: target.hit, request: target.query),
                  !Task.isCancelled, selection == target,
                  let preview = DesktopSearchPreview(target.hit, in: entry) else { return }
            withAnimation(reduced ? nil : .easeOut(duration: 0.18)) { shown = (target, entry, preview) }
        }
        .onDisappear { shown = nil }
    }

    @ViewBuilder private func results(split: Bool) -> some View {
        if resolved?.empty == true {
            if current, !calendar, let first = matches.first {
                HStack(spacing: 18) {
                    Button("那年今日") { open(first) }
                        .font(Font(JournalFace.kai.font(19))).tracking(2).fixedSize()
                        .accessibilityIdentifier("search.revisit")
                    ScrollView(.horizontal) {
                        HStack(spacing: 18) {
                            ForEach(matches) { match in
                                Button(String(match.id.year)) { open(match) }
                                    .font(.custom("Georgia", size: 16))
                                    .foregroundStyle(book.selectedResult == match.id ? WritingInk.gold : WritingInk.mist)
                            }
                        }.scrollTargetLayout()
                    }.scrollPosition($scroll)
                }.frame(maxWidth: 380).padding(.top, 12)
            }
            Spacer(minLength: 0)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    if current && matches.isEmpty {
                        Text(failure ?? "没有找到").foregroundStyle(.secondary).padding(.top, 24)
                    }
                    ForEach(matches) { match in
                        let selected = book.selectedResult == match.id
                        Button { open(match) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 9) {
                                    Text(match.id.description.replacingOccurrences(of: "-", with: " · "))
                                        .font(.custom("Georgia", size: 14)).tracking(0.7).fixedSize()
                                        .foregroundStyle(selected ? WritingInk.gold : WritingInk.moon.opacity(0.67))
                                    if book.reference?.day == match.id {
                                        Image(systemName: "pin").foregroundStyle(WritingInk.gold).accessibilityLabel("参照")
                                    }
                                }
                                Text(match.marked).font(.system(size: 16)).lineSpacing(5)
                                    .lineLimit(split ? 2 : 4).multilineTextAlignment(.leading)
                                    .opacity(!split || selected || hover == match.id ? 1 : 0.78)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 14).contentShape(Rectangle())
                            .overlay(alignment: .leading) {
                                Capsule().fill(WritingInk.gold.opacity(selected ? 0.63 : hover == match.id ? 0.28 : 0))
                                    .frame(width: 1.6, height: 28)
                            }
                        }
                        .onHover { inside in
                            if inside || hover == match.id { hover = inside ? match.id : nil }
                        }
                        .accessibilityIdentifier("search." + match.id.description)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help("回车阅读，按住 Shift 选择参照")
                    }
                }.scrollTargetLayout()
            }
            .scrollPosition($scroll).scrollBounceBehavior(.basedOnSize)
            .animation(reduced ? nil : .easeOut(duration: 0.18)) { $0.opacity(current ? 1 : 0.55) }
            .allowsHitTesting(current).accessibilityHidden(!current)
        }
    }

    // A search publishes an exact prefix, then a replacement list. On return
    // from reading, the remembered day may only be present in that later list.
    private func replace(_ rows: [Match], for query: SearchRequest) {
        // A background refresh invalidates the excerpt, not the reader's position.
        let newQuery = resolved?.term != query.term || resolved?.filter != query.filter ||
            resolved?.dates != query.dates || resolved?.access != query.access
        if let day = book.selectedResult, rows.contains(where: { $0.id == day }),
           newQuery || !matches.contains(where: { $0.id == day }) {
            scroll.scrollTo(id: day, anchor: .center)
        } else if newQuery {
            scroll.scrollTo(edge: query.empty ? .leading : .top)
        }
        resolved = query
        matches = rows
        if book.selectedResult == nil, let first = rows.first, first.passageIndex != nil {
            book.selectedResult = first.id
        }
        failure = nil
        if let hover, !rows.contains(where: { $0.id == hover }) { self.hover = nil }
    }

    private func search() async {
        guard !Task.isCancelled else { return }
        if book.library?.lock.covered == true || (resolved != nil && resolved?.access != store.media.session.openID) {
            resolved = nil
            matches = []
            shown = nil
            failure = nil
            calendar = false
        }
        guard let target = request else { return }
        if target.empty {
            replace(Day(.now).pastYears(in: days).map { Match(id: $0, excerpt: "", late: false) }, for: target)
            return
        }
        do {
            if target.term.count == 1 || (resolved?.term.isEmpty == false && resolved?.term != target.term) {
                try await Task.sleep(for: .milliseconds(45))
            }
            for try await rows in store.searchResults(target.term, media: target.filter, dates: target.dates) {
                guard !Task.isCancelled, target == request else { return }
                replace(rows, for: target)
            }
            if !Task.isCancelled, target == request, let day = book.selectedResult,
               !matches.contains(where: { $0.id == day }) {
                book.selectedResult = matches.first.flatMap { $0.passageIndex == nil ? nil : $0.id }
            }
        } catch {
            guard !Task.isCancelled, target == request, !(error is CancellationError) else { return }
            replace([], for: target)
            failure = error.localizedDescription
        }
    }
}

private extension Match {
    var marked: AttributedString {
        var text = AttributedString(excerpt)
        for span in highlighted.rangeView {
            guard let start = text.characters.index(text.startIndex, offsetBy: span.lowerBound, limitedBy: text.endIndex),
                  let end = text.characters.index(start, offsetBy: span.count, limitedBy: text.endIndex) else { continue }
            text[start..<end].foregroundColor = WritingInk.gold
            text[start..<end].font = .system(size: 16, weight: .medium)
        }
        return text
    }
}

private struct SearchDates: View {
    let days: [Day]
    let dates: ClosedRange<Day>?
    let apply: (ClosedRange<Day>?) -> Void
    @State private var draft: ClosedRange<Day>?

    static func year(_ year: Int) -> ClosedRange<Day>? {
        let prefix = String(format: "%04d-", year)
        guard let first = Day(prefix + "01-01"), let last = Day(prefix + "12-31") else { return nil }
        return first...last
    }

    static func title(_ dates: ClosedRange<Day>) -> String {
        let first = dates.lowerBound, last = dates.upperBound
        if dates == year(first.year) { return "\(first.year) 年" }
        return first == last ? first.description : first.description + "  –  " + last.description
    }

    var body: some View {
        let today = Day(.now)
        let span = draft ?? dates ?? ((days.last ?? today)...(days.first ?? today))
        HStack(spacing: 8) {
            Menu("整年") {
                ForEach(Set(days.map(\.year)).sorted(by: >), id: \.self) { year in
                    Button(String(year)) { apply(Self.year(year)) }
                }
            }.menuStyle(.borderlessButton).fixedSize().disabled(days.isEmpty)
            DayInput(value: span.lowerBound, ceiling: span.upperBound) {
                draft = min($0, span.upperBound)...span.upperBound
            }
            Text("至").foregroundStyle(.secondary)
            DayInput(value: span.upperBound, floor: span.lowerBound) {
                draft = span.lowerBound...max($0, span.lowerBound)
            }
            Button { apply(span) } label: { JournalGlyph.check.frame(width: 20, height: 20).padding(4) }
                .accessibilityLabel("应用日期范围").accessibilityIdentifier("search.range.apply")
        }
    }

    private struct DayInput: NSViewRepresentable {
        let value: Day
        var floor: Day?
        var ceiling: Day?
        let set: (Day) -> Void

        func makeNSView(context: Context) -> Picker {
            let field = Picker()
            field.datePickerStyle = .textFieldAndStepper
            field.datePickerElements = .yearMonthDay
            field.calendar = Calendar(identifier: .gregorian)
            field.timeZone = .gmt
            field.locale = context.environment.locale
            field.focusRingType = .none
            field.drawsBackground = false
            field.isBordered = false
            field.isBezeled = false
            field.textColor = InkTone.gold.color
            field.setAccessibilityLabel(floor == nil ? "起始日期" : "结束日期")
            field.target = field
            field.action = #selector(Picker.changed)
            return field
        }

        func updateNSView(_ field: Picker, context: Context) {
            field.set = set
            field.minDate = floor?.date(in: .gmt)
            field.maxDate = ceiling?.date(in: .gmt)
            if Day(field.dateValue, zone: .gmt) != value { field.dateValue = value.date(in: .gmt) }
        }

        final class Picker: NSDatePicker {
            var set: ((Day) -> Void)?
            @objc func changed() { set?(Day(dateValue, zone: .gmt)) }
        }
    }
}

/// Leave marked text and the candidate window entirely in the field editor.
private struct SearchEntry: NSViewRepresentable {
    let book: DesktopBook
    @Binding var composing: Bool
    let key: (KeyEquivalent) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = Field()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: 16)
        field.textColor = InkTone.ivory.color
        field.placeholderString = "搜索正文、图注或地点"
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel("检索")
        field.setAccessibilityIdentifier("search.field")
        field.setAccessibilityHelp("空格分隔多个词，减号排除，双引号查原词")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let delegate = context.coordinator
        delegate.entry = self
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true, field.stringValue != book.search {
            field.stringValue = book.search
        }
        delegate.requestFocus(in: field)
    }

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            (delegate as? Coordinator)?.requestFocus(in: self)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var entry: SearchEntry
        private var focus: Int?
        init(_ entry: SearchEntry) { self.entry = entry }

        // A field can survive the fade back to the sky, or be updated before it has a window.
        func requestFocus(in field: NSTextField) {
            let book = entry.book, request = book.searchFocus
            guard focus != request, let window = field.window else { return }
            focus = request
            Task { @MainActor [weak field, weak window] in
                guard let field, let window, field.window === window, book.searching, book.searchFocus == request,
                      book.peek == nil, book.sheet == nil, book.library?.lock.covered == false,
                      (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
                if field.currentEditor() == nil { window.makeFirstResponder(field) }
                self.styleEditor(of: field)
            }
        }

        func controlTextDidBeginEditing(_ note: Notification) {
            if let field = note.object as? NSTextField { styleEditor(of: field) }
        }

        func styleEditor(of field: NSTextField) {
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.insertionPointColor = InkTone.gold.color
            editor.selectedTextAttributes = [.backgroundColor: InkTone.gold.color.withAlphaComponent(0.17)]
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            entry.composing = (field.currentEditor() as? NSTextView)?.hasMarkedText() == true
            if !entry.composing { entry.book.search = field.stringValue }
        }

        func controlTextDidEndEditing(_ note: Notification) {
            entry.composing = false
            if let field = note.object as? NSTextField { entry.book.search = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText(), !entry.composing else { return false }
            switch command {
            case #selector(NSResponder.moveUp(_:)): entry.key(.upArrow)
            case #selector(NSResponder.moveDown(_:)): entry.key(.downArrow)
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): entry.key(.return)
            case #selector(NSResponder.cancelOperation(_:)): entry.key(.escape)
            default: return false
            }
            return true
        }
    }
}
