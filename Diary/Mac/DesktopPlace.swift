import SwiftUI

struct DesktopPlace: View {
    let book: DesktopBook
    let part: Passage
    @State private var city = ""
    @State private var place = ""
    @State private var searching = false
    @State private var nearby: [NearbyPlace]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 21) {
            Text(JournalTypography.stamp(part.signature))
            if part.dateOnly != true {
                TextField("城市", text: $city)
                TextField("地点", text: $place)
                    .disabled(city.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if book.desk == nil {
                    Button("附近地点") { searching = true }
                        .disabled(searching)
                    if let nearby {
                        if nearby.isEmpty { Text("没有找到附近的地点，可以直接填写。").font(.caption) }
                        else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 12) {
                                    ForEach(nearby) { site in
                                        Button(site.name) { city = site.city ?? city; place = site.name }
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
                        dismiss()
                        book.run { try await book.move(part.id) }
                    }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完成") {
                    let name = city.trimmingCharacters(in: .whitespacesAndNewlines)
                    let detail = place.trimmingCharacters(in: .whitespacesAndNewlines)
                    book.edit(part.id) {
                        $0.city = name.isEmpty ? nil : name
                        $0.place = name.isEmpty || detail.isEmpty ? nil : detail
                    }
                    dismiss()
                }.foregroundStyle(WritingInk.gold).keyboardShortcut(.defaultAction)
            }
        }
        .task(id: searching) {
            if searching {
                nearby = await book.places.nearby()
                searching = false
            }
        }
        .onAppear { city = part.city ?? ""; place = part.place ?? "" }
        .frame(width: 310).padding(32)
        .buttonStyle(.plain).textFieldStyle(.plain).focusEffectDisabled()
        .background(WritingInk.paper)
    }
}
