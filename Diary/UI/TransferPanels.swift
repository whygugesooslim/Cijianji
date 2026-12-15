import SwiftUI
import UniformTypeIdentifiers

/// Present Files directly. A second SwiftUI sheet can briefly appear empty
/// while the system document picker connects to its file provider.
private struct DestinationPicker: UIViewControllerRepresentable {
    @Binding var file: TransferFile?

    func makeUIViewController(context: Context) -> Host { Host() }

    func updateUIViewController(_ host: Host, context: Context) {
        guard let file, host.item == nil else { return }
        host.item = file
        host.done = { self.file = nil }
        let picker = UIDocumentPickerViewController(forExporting: [file.file], asCopy: true)
        picker.delegate = host
        picker.shouldShowFileExtensions = true
        picker.modalPresentationStyle = .pageSheet
        picker.view.tintColor = .diaryAccent
        picker.presentationController?.delegate = host
        host.present(picker, animated: true)
    }

    static func dismantleUIViewController(_ host: Host, coordinator: ()) {
        host.item?.discard()
        host.item = nil
        host.done = nil
    }

    final class Host: UIViewController, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var item: TransferFile?
        var done: (() -> Void)?
        private func finish() {
            guard let item else { return }
            self.item = nil
            done?()
            done = nil
            item.discard()
        }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish() }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish() }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish() }
    }
}

private struct TransferProgress: ViewModifier {
    let busy: Bool
    @Binding var file: TransferFile?
    @Binding var message: String?
    @State private var showProgress = false

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!busy)
            .interactiveDismissDisabled(busy)
            .overlay {
                if busy && showProgress {
                    ProgressView().padding(20).glassEffect(in: Circle())
                }
            }
            .task(id: busy) {
                showProgress = false
                guard busy else { return }
                do { try await Task.sleep(for: .milliseconds(230)) } catch { return }
                showProgress = true
            }
            .background { DestinationPicker(file: $file).frame(width: 0, height: 0) }
            .alert(DiaryApp.displayName, isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好") {}
            } message: { Text(message ?? "") }
    }
}

struct BackupPanel: View {
    let book: Notebook
    @State private var password = ""
    @State private var confirmation = ""
    private let backupType = UTType(exportedAs: (Bundle.main.bundleIdentifier ?? "app.diary.local") + ".backup",
                                    conformingTo: .data)
    @State private var restoring = false
    @State private var picking = false
    @Binding var busy: Bool
    @State private var message: String?
    @State private var file: TransferFile?

    var body: some View {
        Form {
            GlassSegments(name: "备份方式", options: [false, true], selected: restoring,
                          title: { $0 ? "恢复" : "备份" }) { restoring = $0 }
                .listRowBackground(Color.clear)

            Section {
                SecureField("备份密码", text: $password)
                    .textContentType(restoring ? .password : .newPassword)
                    .accessibilityIdentifier("backup.password")
                if !restoring {
                    SecureField("再次输入", text: $confirmation)
                        .textContentType(.newPassword)
                        .accessibilityIdentifier("backup.confirm")
                }
            } footer: {
                if restoring { Text("仅补入空缺的日期。有差异时保留本机原文。") }
                else { Text("完整备份包含所有日记和原始媒体。请单独保管备份密码，换机恢复时需要它。") }
            }
            Button(restoring ? "选择备份并恢复" : "导出加密备份") {
                if restoring { picking = true }
                else if password != confirmation { message = "两次密码不一致。" }
                else { transfer(from: nil) }
            }
            .accessibilityIdentifier("backup.proceed")
            .disabled(password.isEmpty || (!restoring && (confirmation.isEmpty || book.days.isEmpty)))
        }
        .onChange(of: restoring) { _, _ in password = ""; confirmation = "" }
        .navigationTitle("加密备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [backupType]) { result in
            switch result {
            case .success(let url): transfer(from: url)
            case .failure(let error): message = error.localizedDescription
            }
        }
        .modifier(TransferProgress(busy: busy, file: $file, message: $message))
    }

    private func transfer(from input: URL?) {
        guard !busy, file == nil else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if let input {
                    let report = try await book.store.restore(input, password: password)
                    try await book.refresh()
                    message = report.message
                    Task { await book.updateCloud() }
                } else {
                    file = try await book.store.backup(password: password)
                }
                password = ""
                confirmation = ""
            } catch { message = error.localizedDescription }
        }
    }
}

enum ExportRange: String, CaseIterable, Identifiable {
    case all = "全部"
    case single = "单篇"
    case span = "日期范围"
    case multiple = "多选"
    var id: Self { self }

    func selection(in days: [Day], chosen: Set<Day>, from start: Date, to end: Date) -> Set<Day> {
        switch self {
        case .all: return Set(days)
        case .single: return Set(chosen.intersection(days).sorted().prefix(1))
        case .multiple: return chosen.intersection(days)
        case .span:
            let low = Day(min(start, end))
            let high = Day(max(start, end))
            return Set(days.filter { low <= $0 && $0 <= high })
        }
    }
}

struct ExportPanel: View {
    let book: Notebook
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var kind = ExportKind.text
    @State private var range = ExportRange.all
    @State private var chosen = Set<Day>()
    @State private var start = Date()
    @State private var end = Date()
    @Binding var busy: Bool
    @State private var file: TransferFile?
    @State private var message: String?

    private var selection: Set<Day> {
        range.selection(in: book.days, chosen: chosen, from: start, to: end)
    }

    @ViewBuilder private var ranges: some View {
        if typeSize.isAccessibilitySize {
            Picker("范围", selection: $range) {
                ForEach(ExportRange.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.inline)
        } else {
            GlassSegments(name: "范围", options: ExportRange.allCases, selected: range,
                          title: \.rawValue) { range = $0 }
        }
    }

    var body: some View {
        Form {
            if book.days.isEmpty {
                Text("还没有日记").foregroundStyle(.secondary)
            } else {
                Section {
                    Picker("格式", selection: $kind) {
                        ForEach(ExportKind.allCases) { Text($0.rawValue).tag($0) }
                    }.accessibilityIdentifier("export.kind")
                    ranges
                        .accessibilityIdentifier("export.range")
                        .onChange(of: range) { _, _ in chosen.removeAll() }
                } footer: {
                    Text("导出文件可直接打开，不含备份加密。")
                }
                if range == .span {
                    Section {
                        DatePicker("从", selection: $start, in: ...end, displayedComponents: .date)
                        DatePicker("至", selection: $end, in: start..., displayedComponents: .date)
                    }
                }
                if range == .single || range == .multiple {
                    Section {
                        ForEach(book.days, id: \.self) { day in
                            Button {
                                if range == .single { chosen = [day] }
                                else if !chosen.insert(day).inserted { chosen.remove(day) }
                            } label: {
                                HStack {
                                    Text(day.description).foregroundStyle(.primary).font(.custom("Georgia", size: 17))
                                    Spacer()
                                    if chosen.contains(day) { Image(systemName: "checkmark") }
                                }.contentShape(Rectangle())
                            }
                            .accessibilityAddTraits(chosen.contains(day) ? .isSelected : [])
                        }
                    }
                }
            }
        }
        .onAppear {
            start = book.days.last?.date() ?? .now
            end = book.days.first?.date() ?? .now
        }
        .navigationTitle("导出日记")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("导出", systemImage: "square.and.arrow.up") {
                    guard !busy, file == nil else { return }
                    let selected = selection
                    busy = true
                    Task {
                        defer { busy = false }
                        do { file = try await book.store.export(kind, days: selected) }
                        catch { message = error.localizedDescription }
                    }
                }
                .disabled(selection.isEmpty)
                .accessibilityIdentifier("export.go")
            }
        }
        .modifier(TransferProgress(busy: busy, file: $file, message: $message))
    }
}
