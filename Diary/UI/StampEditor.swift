import SwiftUI

struct StampEditor: View {
    let book: Notebook
    let passage: Passage
    @State private var city: String
    @State private var place: String
    @State private var looking = false
    @State private var nearby: [NearbyPlace]?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    init(book: Notebook, passage: Passage) {
        self.book = book
        self.passage = passage
        _city = State(initialValue: passage.city ?? "")
        _place = State(initialValue: passage.place ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("城市", text: $city)
                        .accessibilityIdentifier("stamp.city")
                    TextField("具体地点（可选）", text: $place)
                        .accessibilityIdentifier("stamp.place")
                    Button { looking = true } label: {
                        HStack {
                            Label("选择附近地点", systemImage: "location")
                            Spacer()
                            if looking { ProgressView() }
                        }
                    }
                    .disabled(looking)
                }
                if let nearby {
                    Section {
                        if nearby.isEmpty {
                            Text("未找到附近地点，可直接填写。").font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(nearby) { result in
                            Button(result.name) {
                                place = result.name
                                city = result.city ?? city
                                self.nearby = nil
                            }
                        }
                    }
                }
                if book.otherAvailable, let day = book.session?.day {
                    let next = book.window.other(than: day)
                    Button(next == book.window.today ? "把这次落笔移到今天" : "把这次落笔移到昨天",
                           systemImage: "calendar.badge.clock") {
                        save()
                        book.perform { try await book.move(passage.id) }
                    }
                    .disabled(invalidPlace)
                    .accessibilityIdentifier("stamp.move")
                }
                if !city.isEmpty || !place.isEmpty {
                    Button("移除地点", role: .destructive) {
                        city = ""
                        place = ""
                        save()
                    }
                }
            }
            .scrollContentBackground(scheme == .light ? .hidden : .automatic)
            .background { if scheme == .light { WritingInk.paper.ignoresSafeArea() } }
            .navigationTitle("落款")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", systemImage: "checkmark") { save() }
                        .disabled(invalidPlace)
                        .accessibilityIdentifier("stamp.save")
                }
            }
            .task(id: looking) {
                guard looking, !Task.isCancelled else { return }
                let result = await book.places.nearby()
                guard !Task.isCancelled, looking else { return }
                nearby = result
                looking = false
            }
            .onDisappear {
                if looking { book.places.cancelNearby() }
                looking = false
            }
        }
    }

    private var invalidPlace: Bool {
        city.trimmingCharacters(in: .whitespaces).isEmpty && !place.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func save() {
        book.specify(passage.id, city: city, place: place)
        dismiss()
    }
}
