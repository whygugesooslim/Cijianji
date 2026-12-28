import DiaryDomain
import SwiftUI

struct StampEditor: View {
    let book: Notebook
    let passage: Passage
    @State private var location: PassageStamp.LocationEdit
    @State private var looking = false
    @State private var nearby: [NearbyPlace]?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    init(book: Notebook, passage: Passage) {
        self.book = book
        self.passage = passage
        _location = State(initialValue: .init(passage))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("城市", text: $location.city)
                        .accessibilityIdentifier("stamp.city")
                    TextField("具体地点（可选）", text: $location.place)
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
                                location.place = result.name
                                location.city = result.city ?? location.city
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
                if !location.city.isEmpty || !location.place.isEmpty {
                    Button("移除地点", role: .destructive) {
                        location.city = ""
                        location.place = ""
                        save()
                    }
                }
            }
            .scrollContentBackground(scheme == .light ? .hidden : .automatic)
            .background { if scheme == .light { WritingInk.paper.ignoresSafeArea() } }
            .navigationTitle("落款")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: book.passages.first { $0.id == passage.id }, initial: true) { _, part in
                location.refresh(part)
            }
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
        location.city.trimmingCharacters(in: .whitespaces).isEmpty &&
            !location.place.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func save() {
        location.save(book.specify)
        dismiss()
    }
}
