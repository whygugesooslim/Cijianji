import SwiftUI
import UniformTypeIdentifiers

private enum FileRequest {
    case export(TransferFile)
    case restore(UTType)
}

private enum TransferPhase {
    case idle, showingProgress, inFiles
}

struct FilePickerTiming {
    static let progressDelay = Duration.milliseconds(230)
    var lastDismissal: ContinuousClock.Instant?

    func preparation(started: ContinuousClock.Instant, now: ContinuousClock.Instant = .now,
                     loadedAt: ContinuousClock.Instant? = nil, reduced: Bool = false) -> Duration {
        // viewDidAppear reports presentation, not the first row in Files.
        let elapsed = now - started
        let retry = lastDismissal.map { started - $0 < .seconds(30) && elapsed < .seconds(2) } ?? false
        let estimate = min(retry ? .milliseconds(280) : .seconds(1), max(.zero, elapsed - Self.progressDelay) / 2)
        // Only a reused document picker can take credit for work before the tap.
        // The first 50 ms of the 300 ms slide show just the top edge. A fade
        // exposes the entire grid at once, so never borrow time from it.
        let prepared = loadedAt.map { max(.zero, started - $0) } ?? .zero
        let edge: Duration = reduced ? .zero : .milliseconds(50)
        return max(.zero, estimate - prepared - edge)
    }
}

private struct FilePicker: UIViewControllerRepresentable {
    @Binding var request: FileRequest?
    @Binding var phase: TransferPhase
    let anticipatedType: UTType?
    let didOpen: ((URL) -> Void)?

    func makeUIViewController(context: Context) -> Host { Host() }

    func updateUIViewController(_ host: Host, context: Context) {
        guard host.done == nil else { return }
        let environment = context.environment
        let style: UIUserInterfaceStyle = environment.colorScheme == .dark ? .dark : .light
        guard let request else {
            let allowed = environment.scenePhase == .active && !environment.diaryResourcesLimited
            host.prepare(allowed ? anticipatedType : nil, style: style)
            return
        }
        let picker: UIDocumentPickerViewController
        switch request {
        case let .export(file):
            host.item = file
            // Only the disposable result may be moved, never a library file.
            picker = UIDocumentPickerViewController(forExporting: [file.file], asCopy: false)
        case let .restore(type):
            picker = host.prepared(for: type) ?? UIDocumentPickerViewController(forOpeningContentTypes: [type])
        }
        let loadedAt = host.standby === picker ? host.loadedAt : nil
        host.releasePreparation()
        host.done = { url in
            self.phase = .idle
            self.request = nil
            if case .restore = request, let url { didOpen?(url) }
        }
        // The sky determines the window style, but Files belongs to Settings.
        // Supply its appearance before UIKit loads the first view.
        picker.overrideUserInterfaceStyle = style
        if case .export = request { picker.shouldShowFileExtensions = true }
        host.active = picker
        picker.delegate = host
        picker.view.tintColor = .diaryAccent
        picker.presentationController?.delegate = host
        // Start the real picker as soon as the export exists or Open is tapped.
        // Leave the drawer live underneath it. Never inspect the provider's views.
        picker.view.alpha = 0
        picker.view.accessibilityElementsHidden = true
        let reduceMotion = environment.accessibilityReduceMotion
        let started = ContinuousClock.now
        host.present(picker, animated: true) { [weak host] in
            guard let host, host.active === picker else { return }
            let preparation = host.timing.preparation(started: started, loadedAt: loadedAt, reduced: reduceMotion)
            host.preparation = Task { @MainActor [weak host] in
                if preparation > .zero {
                    do { try await Task.sleep(for: preparation) } catch { return }
                }
                guard host?.active === picker, let surface = picker.viewIfLoaded else { return }
                if !reduceMotion {
                    surface.transform = CGAffineTransform(translationX: 0, y: surface.bounds.height)
                    surface.alpha = 1
                }
                UIView.animate(withDuration: reduceMotion ? 0.14 : 0.3, delay: 0, options: .curveEaseInOut) {
                    surface.transform = .identity
                    surface.alpha = 1
                } completion: { _ in
                    guard host?.active === picker else { return }
                    surface.accessibilityElementsHidden = false
                    // Restore the button only after the sheet covers it.
                    self.phase = .inFiles
                    if UIAccessibility.isVoiceOverRunning {
                        UIAccessibility.post(notification: .screenChanged, argument: nil)
                    }
                }
            }
        }
    }

    static func dismantleUIViewController(_ host: Host, coordinator: ()) {
        host.reset()
    }

    final class Host: UIViewController, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        weak var active: UIDocumentPickerViewController?
        var timing = FilePickerTiming()
        var preparation: Task<Void, Never>?
        var item: TransferFile?
        var done: ((URL?) -> Void)?

        private var anticipated: UTType?
        private(set) var standby: UIDocumentPickerViewController?
        private(set) var loadedAt: ContinuousClock.Instant?

        func prepare(_ type: UTType?, style: UIUserInterfaceStyle) {
            // A directory picker starts Files without supplying an unfinished
            // export. Restore can reuse its own picker. Never present the primer.
            guard type != anticipated else { return }
            releasePreparation()
            anticipated = type
            guard let type else { return }
            preparation = Task { @MainActor [weak self] in
                // Let the settings navigation settle. A tap always takes priority.
                do { try await Task.sleep(for: FilePickerTiming.progressDelay) } catch { return }
                guard let self, self.done == nil else { return }
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [type])
                picker.overrideUserInterfaceStyle = style
                picker.loadViewIfNeeded()
                standby = picker
                loadedAt = .now
            }
        }

        func prepared(for type: UTType) -> UIDocumentPickerViewController? {
            type == anticipated ? standby : nil
        }

        func releasePreparation() {
            // A cancelled restore may immediately request the same type again.
            anticipated = nil
            preparation?.cancel()
            preparation = nil
            standby = nil
            loadedAt = nil
        }

        func reset() {
            releasePreparation()
            active = nil
            done = nil
            // Cancelling an originals export can leave thousands of files.
            if let item { Task.detached(priority: .utility) { item.discard() } }
            item = nil
        }

        private func finish(_ picker: UIViewController, url: URL? = nil) {
            guard active === picker, let done else { return }
            timing.lastDismissal = .now
            reset()
            done(url)
        }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            finish(presentationController.presentedViewController)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(controller) }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(controller, url: urls.first)
        }
    }
}

private struct TransferRing: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        if let fraction = configuration.fractionCompleted, fraction > 0 {
            Circle()
                .stroke(.primary.opacity(0.16), lineWidth: 2.5)
                .overlay {
                    Circle().trim(from: 0, to: fraction)
                        .stroke(.primary, style: .init(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                // One last unit belongs to the move or database commit.
                .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down)))
        } else {
            ProgressView().progressViewStyle(.circular)
        }
    }
}

private struct TransferIndicator: View {
    let waiting: Bool
    let progress: Progress

    var body: some View {
        Group {
            if waiting { ProgressView().accessibilityLabel("正在打开文件") }
            else { ProgressView(progress).progressViewStyle(TransferRing()).accessibilityLabel("处理进度") }
        }
        .frame(width: 20, height: 20)
        .accessibilityIdentifier("transfer.progress")
        .transition(.opacity)
    }
}

private struct TransferProgress: ViewModifier {
    let busy: Bool
    @Binding var phase: TransferPhase
    @Binding var request: FileRequest?
    @Binding var message: String?
    let anticipatedType: UTType?
    var didOpen: ((URL) -> Void)? = nil
    @Environment(\.measuringDrawer) private var measuring

    func body(content: Content) -> some View {
        let active = busy || (request != nil && phase != .inFiles)
        content
            .allowsHitTesting(!busy && request == nil)
            .interactiveDismissDisabled(busy)
            .task(id: active) {
                guard active else {
                    if phase == .showingProgress { phase = .idle }
                    return
                }
                do { try await Task.sleep(for: FilePickerTiming.progressDelay) } catch { return }
                if phase == .idle { phase = .showingProgress }
            }
            .background {
                if !measuring {
                    FilePicker(request: $request, phase: $phase, anticipatedType: busy ? nil : anticipatedType, didOpen: didOpen)
                        .frame(width: 0, height: 0)
                }
            }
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
    @Binding var busy: Bool
    @State private var progress = Progress(totalUnitCount: -1)
    @State private var message: String?
    @State private var request: FileRequest?
    @State private var phase = TransferPhase.idle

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
            Button {
                guard !busy, request == nil else { return }
                if !restoring && password != confirmation {
                    message = "两次密码不一致。"
                    return
                }
                // Ending editing from updateUIViewController re-enters SwiftUI
                // while the password field is updating its focus.
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                if restoring {
                    request = .restore(backupType)
                } else {
                    transfer(from: nil)
                }
            } label: {
                HStack {
                    Text(restoring ? "选择备份并恢复" : "导出加密备份")
                    Spacer()
                    Color.clear.frame(width: 20, height: 20).overlay {
                        if phase == .showingProgress {
                            TransferIndicator(waiting: request != nil, progress: progress)
                        }
                    }
                }
            }
            .accessibilityIdentifier("backup.proceed")
            .disabled(password.isEmpty || (!restoring && (confirmation.isEmpty || book.days.isEmpty)))
        }
        .onChange(of: restoring) { _, _ in password = ""; confirmation = "" }
        .navigationTitle("加密备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(TransferProgress(busy: busy, phase: $phase, request: $request, message: $message,
                                   anticipatedType: restoring ? backupType : (book.days.isEmpty ? nil : .folder),
                                   didOpen: { transfer(from: $0) }))
    }

    private func transfer(from input: URL?) {
        guard !busy, request == nil else { return }
        progress = Progress(totalUnitCount: -1)
        busy = true
        Task {
            defer { busy = false }
            do {
                if let input {
                    let report = try await book.store.restore(input, password: password, progress: progress)
                    try await book.refresh()
                    message = report.message
                    Task { await book.updateCloud() }
                } else {
                    request = .export(try await book.store.backup(password: password, progress: progress))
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
    @State private var progress = Progress(totalUnitCount: -1)
    @State private var request: FileRequest?
    @State private var phase = TransferPhase.idle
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
                Button {
                    guard !busy, request == nil else { return }
                    let selected = selection
                    progress = Progress(totalUnitCount: -1)
                    busy = true
                    Task {
                        defer { busy = false }
                        do { request = .export(try await book.store.export(kind, days: selected, progress: progress)) }
                        catch { message = error.localizedDescription }
                    }
                } label: {
                    ZStack {
                        Image(systemName: "square.and.arrow.up").opacity(phase == .showingProgress ? 0 : 1)
                        if phase == .showingProgress {
                            TransferIndicator(waiting: request != nil, progress: progress)
                                .tint(Color(uiColor: .systemBackground))
                        }
                    }
                }
                .buttonStyle(.glassProminent).buttonBorderShape(.circle)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("导出")
                .accessibilityAddTraits(.isButton)
                .disabled(selection.isEmpty)
                .accessibilityIdentifier("export.go")
            }
        }
        .modifier(TransferProgress(busy: busy, phase: $phase, request: $request, message: $message,
                                   anticipatedType: book.days.isEmpty ? nil : .folder))
    }
}
