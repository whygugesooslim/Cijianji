import SwiftUI

/// Only created when the calendar is opened. Changing a picker does not run a
/// search until both bounds are confirmed. Years are taken from the sky's dates.
struct SearchDatePicker: View {
    struct Options {
        let years: [Int]
        let first: Date
        let last: Date

        init(days: [Day], selection: ClosedRange<Day>?) {
            var years = [Int]()
            for day in days where years.last != day.year { years.append(day.year) }
            self.years = years
            first = (selection?.lowerBound ?? days.last ?? Day(.now)).date(in: .gmt)
            last = (selection?.upperBound ?? days.first ?? Day(.now)).date(in: .gmt)
        }
    }

    static let height: CGFloat = 44 + 48
    let years: [Int]
    let selection: ClosedRange<Day>?
    let visible: CGFloat
    let apply: (ClosedRange<Day>) -> Void
    @State private var start: Date
    @State private var end: Date

    init(_ options: Options, selection: ClosedRange<Day>?, visible: CGFloat, apply: @escaping (ClosedRange<Day>) -> Void) {
        years = options.years
        self.selection = selection
        self.visible = visible
        self.apply = apply
        _start = State(initialValue: options.first)
        _end = State(initialValue: options.last)
    }

    static func year(_ year: Int) -> ClosedRange<Day>? {
        let prefix = String(format: "%04d-", year)
        guard let first = Day(prefix + "01-01"), let last = Day(prefix + "12-31") else { return nil }
        return first...last
    }

    static func title(_ dates: ClosedRange<Day>) -> String {
        let first = dates.lowerBound, last = dates.upperBound
        if dates == year(first.year) { return "\(first.year) 年" }
        if first == last { return first.description }
        return first.description + "  –  " + last.description
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("整年").font(.subheadline).foregroundStyle(.secondary)
                GeometryReader { bounds in
                    let count = max(1, Int(bounds.size.width / 60))
                    let width = years.count >= count ? bounds.size.width / CGFloat(count) : 60
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 0) {
                                ForEach(years, id: \.self) { yearButton($0, width: width) }
                            }
                            .scrollTargetLayout()
                            .frame(minWidth: bounds.size.width, alignment: .trailing)
                        }
                        .scrollIndicators(.hidden)
                        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                        .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
                        .onAppear {
                            if years.count > count, let year = selection?.lowerBound.year {
                                proxy.scrollTo(year, anchor: .leading)
                            }
                        }
                    }
                }
            }
            .frame(height: 44)
            .opacity(reveal(upTo: 44))
            HStack(spacing: 8) {
                DateButton(start: true, date: $start, other: end)
                Text("至").font(.subheadline).foregroundStyle(.secondary)
                DateButton(start: false, date: $end, other: start)
                Button {
                    apply(Day(start, zone: .gmt)...Day(end, zone: .gmt))
                } label: { JournalGlyph.check }
                    .buttonStyle(JournalButtonStyle(resting: 0.85))
                    .accessibilityLabel("应用日期范围")
                    .accessibilityIdentifier("search.range.apply")
            }
            .frame(height: 48)
            .opacity(reveal(upTo: Self.height))
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    // Fade within the row's vertical padding instead of cutting through digits.
    private func reveal(upTo edge: CGFloat) -> Double {
        min(1, max(0, 1 - (edge - visible) / 10))
    }

    private func yearButton(_ year: Int, width: CGFloat) -> some View {
        let selected = selection?.lowerBound.year == year && selection == Self.year(year)
        return Button {
            if let span = Self.year(year) { apply(span) }
        } label: {
            Text(verbatim: String(year))
                .font(.custom("Georgia", size: 16, relativeTo: .callout))
                .tracking(0.8).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(selected ? WritingInk.gold : WritingInk.moon)
                .frame(width: width, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(year) + " 年全年")
        .accessibilityIdentifier("search.range.year." + String(year))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // A pair of native compact pickers can exceed the entire drawer width.
    // Give the dates flexible labels and load only the calendar being edited.
    private struct DateButton: View {
        let start: Bool
        @Binding var date: Date
        let other: Date
        @State private var presented = false

        var body: some View {
            let label = start ? "起始日期" : "截止日期"
            let title = Day(date, zone: .gmt).description
            Button { presented = true } label: {
                Text(verbatim: title)
                    .font(.custom("Georgia", size: 16, relativeTo: .callout))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: 44)
                    .background { Capsule().fill(WritingInk.mist.opacity(0.1)).frame(height: 34) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityValue(title)
            .accessibilityIdentifier(start ? "search.range.from" : "search.range.to")
            .popover(isPresented: $presented) {
                Group {
                    if start { DatePicker(label, selection: $date, in: ...other, displayedComponents: .date) }
                    else { DatePicker(label, selection: $date, in: other..., displayedComponents: .date) }
                }
                .labelsHidden()
                .datePickerStyle(.graphical)
                .environment(\.calendar, Calendar(identifier: .gregorian))
                .environment(\.timeZone, .gmt)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .tint(WritingInk.gold)
                .frame(width: 320)
                .fixedSize(horizontal: false, vertical: true)
                .presentationCompactAdaptation(.popover)
                .onChange(of: date) { presented = false }
            }
        }
    }
}

struct SearchDateSummary: View {
    let dates: ClosedRange<Day>
    let edit: () -> Void
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: edit) {
                Text(verbatim: SearchDatePicker.title(dates))
                    .font(.subheadline.monospacedDigit()).foregroundStyle(WritingInk.gold)
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .accessibilityIdentifier("search.range.edit")
            Button(action: clear) {
                Text("清除").font(.subheadline).foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("清除日期筛选")
            .accessibilityIdentifier("search.range.clear")
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .buttonStyle(.plain)
    }
}
