import DiaryDomain
import SwiftUI

/// Resolve one day at a time. Never create an editor from an unconfirmed remote page.
struct WritingReviewPanel: View {
    let sync: FolderSync
    let committed: @MainActor () async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var days: [Day] = []
    @State private var selected: Day?
    @State private var review: WritingReview?
    @State private var notice: String?
    @State private var saving = false
    @State private var confirm = false
    @State private var request = UUID()

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Text("核对异稿").font(.title3.bold())
                Spacer()
                Button("完成") { dismiss() }.disabled(saving)
                    .keyboardShortcut(.cancelAction)
            }
            if days.count > 1 {
                Picker("日期", selection: $selected) {
                    ForEach(days, id: \.self) { Text($0.description).tag(Optional($0)) }
                }
                .pickerStyle(.menu)
                .onChange(of: selected) { _, _ in review = nil }
                .disabled(saving)
            } else if let day = selected {
                Text(day.description).font(.body.monospacedDigit())
            }
            if let notice {
                Text(notice).foregroundStyle(.secondary)
                Button("重新核对") { request = UUID() }
            } else if let review {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        version("这台设备", review.local)
                        ForEach(Array(review.incoming.enumerated()), id: \.offset) { i, entry in
                            version("来稿 \(i + 1)", entry)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if review.canKeepAll {
                    Button("保留各稿") { confirm = true }
                        .buttonStyle(.glass).disabled(saving || sync.running)
                        .accessibilityIdentifier("folder.keepAll")
                        .confirmationDialog("保留这一天的各份异稿？", isPresented: $confirm, titleVisibility: .visible) {
                            Button("保留各稿") { saving = true }
                        } message: {
                            Text("不同内容将分别保留，遇到删除时会留下另一份修改。核对完原件后同步到其他设备。")
                        }
                } else {
                    Text("这一天已封存，或暂时无法确认版本来源。各稿会原样保留，其他日期照常同步。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else { ProgressView() }
        }
        .padding(24)
        .foregroundStyle(WritingInk.moon).tint(WritingInk.gold)
        .privacySensitive().interactiveDismissDisabled(saving)
        #if os(macOS)
        .frame(width: 480, height: 540)
        #endif
        .task(id: request) {
            notice = nil
            review = nil
            selected = nil
            do {
                let list = try await sync.conflictDays()
                try Task.checkCancellation()
                days = list
                selected = list.first
                if list.isEmpty { dismiss() }
            } catch { report(error) }
        }
        .task(id: selected) {
            guard let day = selected else { return }
            notice = nil
            do {
                let page = try await sync.review(day)
                try Task.checkCancellation()
                if day == selected { review = page }
            } catch { report(error) }
        }
        .task(id: saving) {
            guard saving, let review else { return }
            defer { saving = false }
            do {
                try await sync.keepAll(review)
                await committed()
                try Task.checkCancellation()
                if sync.hasConflicts { request = UUID() } else { dismiss() }
            } catch { report(error) }
        }
        .onChange(of: phase) { _, value in
            if value == .background { dismiss() }
        }
        .onDisappear { review = nil }
    }

    private func report(_ error: Error) {
        guard !Task.isCancelled else { return }
        notice = FolderSync.explanation(error)
    }

    private func version(_ title: String, _ page: JournalEntry?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).foregroundStyle(WritingInk.gold)
            if let page, !page.isEmpty {
                if !page.passages.isEmpty { passages(page.passages) }
                if !page.late.isEmpty {
                    Text(page.additionalTitle).font(.subheadline).foregroundStyle(.secondary)
                    passages(page.late)
                }
                if review?.includesDeletion(in: page) == true {
                    Text("部分落笔已删除").font(.callout).foregroundStyle(.secondary)
                }
            } else { Text("这份记录已删除或没有正文。").foregroundStyle(.secondary) }
        }
    }

    // A passage ID is unique only within a page. A shared lazy stack
    // flattens adjacent ForEach lists and can drop the other versions.
    private func passages(_ parts: [Passage]) -> some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(parts) { passage($0) }
        }
    }

    private func passage(_ part: Passage) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(part.blocks) { block in
                if !block.assets.isEmpty {
                    Text(block.mediaLabel).font(.callout).foregroundStyle(.secondary)
                }
                if !block.text.isEmpty { Text(verbatim: block.text) }
            }
            if let stamp = part.beganAt, part.dateOnly != true {
                Text(stamp, format: .dateTime.hour().minute().timeZone(.specificName(.short)))
                    .environment(\.timeZone, TimeZone(secondsFromGMT: part.offsetSeconds) ?? .gmt)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
