import DiaryDomain
import SwiftUI

struct DesktopPlace: View {
    let book: DesktopBook
    let part: Passage
    @State private var location: PassageStamp.LocationEdit
    @State private var searching = false
    @State private var nearby: [NearbyPlace]?
    @Environment(\.dismiss) private var dismiss

    init(book: DesktopBook, part: Passage) {
        self.book = book
        self.part = part
        _location = State(initialValue: .init(part))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 21) {
            Text(JournalTypography.stamp(part.signature))
            if part.dateOnly != true {
                TextField("城市", text: $location.city)
                TextField("地点", text: $location.place)
                    .disabled(location.city.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if book.desk == nil {
                    Button("附近地点") { searching = true }
                        .disabled(searching)
                    if let nearby {
                        if nearby.isEmpty { Text("没有找到附近的地点，可以直接填写。").font(.caption) }
                        else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 12) {
                                    ForEach(nearby) { site in
                                        Button(site.name) {
                                            location.city = site.city ?? location.city
                                            location.place = site.name
                                        }
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(height: 120)
                        }
                    }
                }
            }
            HStack(spacing: 22) {
                if book.desk == nil, let day = book.session?.day, WritingWindow().includes(day) {
                    Button(day == WritingWindow().today ? "移到昨天" : "移到今天") {
                        save()
                        book.run { try await book.move(part.id) }
                    }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完成", action: save).foregroundStyle(WritingInk.gold).keyboardShortcut(.defaultAction)
            }
        }
        .task(id: searching) {
            if searching {
                nearby = await book.places.nearby()
                searching = false
            }
        }
        .onChange(of: book.passages.first { $0.id == part.id }, initial: true) { _, part in
            location.refresh(part)
        }
        .frame(width: 310).padding(32)
        .buttonStyle(.plain).textFieldStyle(.plain).focusEffectDisabled()
        .background(WritingInk.paper)
    }

    private func save() {
        location.save(book.specify)
        dismiss()
    }
}
