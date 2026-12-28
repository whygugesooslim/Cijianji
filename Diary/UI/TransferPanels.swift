import DiaryDomain
import SwiftUI
import UniformTypeIdentifiers

enum FilePickerResult {
    case selected(URL), cancelled, failed
}

// SwiftUI can remove a panel between producing a file and mounting its picker.
// During that interval exactly one pending request owns the temporary directory.
@MainActor
final class PendingExport {
    private var item: TransferFile?
    private let revision: Int
    private var backup: BackupDelivery?

    init(_ item: TransferFile, revision: Int, backup: BackupDelivery? = nil) {
        self.item = item
        self.revision = revision
        self.backup = backup
    }

    func take(for lock: PrivacyLock) -> TransferFile? {
        guard lock.status == .open, lock.revision == revision, !lock.inBackground,
              backup == nil || backup?.accessID == lock.access.openID else {
            discard()
            return nil
        }
        defer { item = nil }
        return item
    }

    func finishBackup(_ result: FilePickerResult, for lock: PrivacyLock) async -> String? {
        guard item == nil, let backup else { return nil }
        self.backup = nil
        switch result {
        case .cancelled: return nil
        case .failed:
            guard backup.isCurrent(for: lock, revision: revision) else { return nil }
            return "未能确认备份已保存，本机密钥未更改。请重新导出。"
        case .selected: return await backup.saved(using: lock, revision: revision)
        }
    }

    func discard() {
        item?.discardInBackground()
        item = nil
        backup = nil
    }

    deinit { item?.discardInBackground() }
}

private enum FileRequest {
    case export(PendingExport)
    case open(UTType)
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
    @Environment(PrivacyLock.self) private var lock
    @Binding var request: FileRequest?
    @Binding var phase: TransferPhase
    let anticipatedType: UTType?
    var didExport: ((PendingExport, FilePickerResult) -> Void)? = nil
    let didOpen: ((URL) -> Void)?

    func makeUIViewController(context: Context) -> Host { Host() }

    func updateUIViewController(_ host: Host, context: Context) {
        if request == nil, host.done != nil { host.reset(dismissing: true) }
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
        case let .export(pending):
            guard let file = pending.take(for: lock) else {
                // The panel may be remounted after its request expired. Only
                // clear that request, never a retry issued in the meantime.
                Task { @MainActor in
                    guard case let .export(latest) = self.request, latest === pending else { return }
                    self.request = nil
                    self.phase = .idle
                }
                return
            }
            host.item = file
            // Only the disposable result may be moved, never a library file.
            picker = UIDocumentPickerViewController(forExporting: [file.file], asCopy: false)
        case let .open(type):
            picker = host.prepared(for: type) ?? UIDocumentPickerViewController(forOpeningContentTypes: [type], asCopy: false)
        }
        let loadedAt = host.standby === picker ? host.loadedAt : nil
        host.releasePreparation()
        host.done = { result in
            if case let .export(pending) = request {
                guard case let .export(latest) = self.request, latest === pending else { return }
            }
            self.phase = .idle
            self.request = nil
            switch request {
            case let .export(pending): didExport?(pending, result)
            case .open:
                if case let .selected(url) = result { didOpen?(url) }
            }
        }
        // The sky determines the window style, but Files belongs to Settings.
        // Supply its appearance before UIKit loads the first view.
        picker.overrideUserInterfaceStyle = style
        if case .export = request { picker.shouldShowFileExtensions = true }
        picker.delegate = host
        picker.view.tintColor = .diaryAccent
        picker.presentationController?.delegate = host
        // Start the real picker as soon as the export exists or Open is tapped.
        // Leave the drawer live underneath it. Never inspect the provider's views.
        picker.view.alpha = 0
        picker.view.accessibilityElementsHidden = true
        let reduceMotion = environment.accessibilityReduceMotion
        let started = ContinuousClock.now
        host.show(picker, rejected: { [weak host] in host?.finish(picker, .failed) }) { [weak host] in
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
        host.reset(dismissing: true)
    }

    final class Host: PickerHost, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var timing = FilePickerTiming()
        var preparation: Task<Void, Never>?
        var item: TransferFile?
        var done: ((FilePickerResult) -> Void)?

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
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [type], asCopy: false)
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

        func reset(dismissing: Bool) {
            releasePreparation()
            (active as? UIDocumentPickerViewController)?.delegate = nil
            releasePicker(dismissing: dismissing)
            done = nil
            // Cancelling an originals export can leave thousands of files.
            item?.discardInBackground()
            item = nil
        }

        func finish(_ picker: UIViewController, _ result: FilePickerResult) {
            guard active === picker, let done else { return }
            timing.lastDismissal = .now
            reset(dismissing: false)
            done(result)
        }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            finish(presentationController.presentedViewController, .cancelled)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(controller, .cancelled) }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(controller, urls.first.map(FilePickerResult.selected) ?? .failed)
        }
    }
}

/// Reuse the same Files transition and appearance as backup and restore.
struct SyncFolderButton: View {
    let book: Notebook
    private var sync: FolderSync { book.sync }
    @Environment(\.measuringDrawer) private var measuring
    @State private var request: FileRequest?
    @State private var phase = TransferPhase.idle
    @State private var confirming = false
    @State private var switching = false
    // Both choices use one prepared picker. Only archiving has no pairing intent.
    @State private var intent: FolderIntent? = .join

    var body: some View {
        if let cleanup = sync.cleanup {
            Button { sync.interrupt() } label: {
                HStack {
                    Text("停止整理")
                    Spacer()
                    ProgressView(cleanup.progress)
                        .progressViewStyle(TransferRing())
                        .frame(width: 20, height: 20)
                }
            }
        } else if sync.enabled {
            Button("整理同步文件夹") { confirming = true }
                .disabled(request != nil || sync.running || sync.configuring)
                .accessibilityIdentifier("folder.tidy")
                .confirmationDialog("整理同步文件夹", isPresented: $confirming) {
                    Button("整理旧批次") { tidy() }
                    if sync.canArchive {
                        Button("同时移出未引用附件…") {
                            intent = nil
                            request = .open(.folder)
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text(sync.canArchive
                         ? "请先将所有设备更新至 1.14.2 或更高版本。仅清理已有替代的旧批次。如要移出超过 30 天未引用的附件，请另选空文件夹保留密文。"
                         : "请先将所有设备更新至 1.14.2 或更高版本。仅清理已有替代的旧批次，保留日记和附件。")
                }
        }
        if !sync.enabled {
            Button("创建同步") { choose(.create) }
                .disabled(request != nil || sync.configuring || sync.running)
                .accessibilityIdentifier("folder.create")
        }
        connection
            .disabled(request != nil || sync.configuring || sync.running)
    }

    // A disclosure's children are separate Form rows. Keep the Files host on
    // its persistent label so opening or folding the options cannot replace it.
    @ViewBuilder private var picker: some View {
        if !measuring {
            FilePicker(request: $request, phase: $phase, anticipatedType: .folder, didOpen: { url in
                guard book.ownsSettings else { return }
                if let intent { Task { if book.ownsSettings { await sync.select(url, for: intent) } } }
                else { tidy(archive: url) }
            })
            .frame(width: 0, height: 0)
        }
    }

    @ViewBuilder private var connection: some View {
        if sync.enabled {
            DisclosureGroup(isExpanded: $switching) {
                Button("加入已有同步") { choose(.join) }
                    .accessibilityIdentifier("folder.choose")
                Button("创建同步") { choose(.create) }
                    .accessibilityIdentifier("folder.create")
                Button("重新选择原文件夹") { choose(.renew) }
                    .accessibilityIdentifier("folder.renew")
            } label: {
                Text("更换同步文件夹").foregroundStyle(.tint)
                    .accessibilityIdentifier("folder.change")
                    .background { picker }
            }
            .onChange(of: phase) { _, phase in
                // Fold the options back only once Files covers the drawer.
                if phase == .inFiles { switching = false }
            }
        } else {
            Button("加入已有同步") { choose(.join) }
                .accessibilityIdentifier("folder.choose")
                .background { picker }
        }
    }

    private func choose(_ intent: FolderIntent) {
        self.intent = intent
        request = .open(.folder)
    }

    private func tidy(archive: URL? = nil) {
        Task { await book.syncFolder(manual: true, cleanup: FolderCleanup(archive: archive)) }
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
            else {
                // Do not enqueue a UI update for every day, file and chunk.
                // Cancellation and handoff remain immediate, independent of the ring.
                TimelineView(.periodic(from: .now, by: 1.0 / 15)) { _ in
                    ProgressView(value: min(1, max(0, progress.fractionCompleted)))
                        .progressViewStyle(TransferRing()).accessibilityLabel("处理进度")
                }
            }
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
    var didExport: ((PendingExport, FilePickerResult) -> Void)? = nil
    var adopt: (() -> Void)? = nil
    @Environment(PrivacyLock.self) private var lock
    @Environment(\.measuringDrawer) private var measuring

    func body(content: Content) -> some View {
        let active = busy || (request != nil && phase != .inFiles)
        content
            .allowsHitTesting(request == nil)
            .onChange(of: lock.revision) {
                if case let .export(pending) = request {
                    pending.discard()
                    request = nil
                    phase = .idle
                }
            }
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
                    FilePicker(request: $request, phase: $phase, anticipatedType: busy ? nil : anticipatedType,
                               didExport: didExport, didOpen: didOpen)
                        .frame(width: 0, height: 0)
                }
            }
            .alert(DiaryApp.displayName, isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                if let adopt {
                    Button("沿用这把密钥", action: adopt)
                    Button("暂不使用", role: .cancel) {}
                } else { Button("好") {} }
            } message: { Text(message ?? "") }
    }
}

struct BackupPanel: View {
    let book: Notebook
    var repaired: ((LibraryUsage) -> Void)? = nil
    @Environment(PrivacyLock.self) private var lock
    @Environment(\.measuringDrawer) private var measuring
    @ScaledMetric(relativeTo: .footnote) private var noteHeight = 35
    @ScaledMetric(relativeTo: .body) private var fieldHeight = 62
    @State private var mode = Mode.backup
    @State private var password = ""
    @State private var card: RecoveryCard?
    @State private var confirming = false
    @State private var replace = false
    @State private var replacingKey = false
    @State private var adoption: Data?
    @State private var operation: Task<Void, Never>?
    @State private var progress = Progress(totalUnitCount: -1)
    @State private var message: String?
    @State private var request: FileRequest?
    @State private var phase = TransferPhase.idle

    private enum Mode: String, CaseIterable { case backup = "备份", verify = "验证", restore = "恢复" }
    private let backupType = UTType(exportedAs: (Bundle.main.bundleIdentifier ?? "app.diary.local") + ".backup",
                                    conformingTo: .data)
    private var busy: Bool { operation != nil }
    private var writing: Bool { repaired == nil && mode == .backup }
    private var creating: Bool { writing && (!lock.hasRecoveryKey || card != nil) }
    private var showingCard: Bool { card != nil && !confirming }
    private var feedback: Bool { busy && phase == .showingProgress }

    private var title: String {
        if feedback { return progress.isCancelled ? "正在取消" : "取消" }
        if repaired != nil { return "选择备份并补回" }
        if mode == .verify { return "选择备份并验证" }
        if mode == .restore { return "选择备份并恢复" }
        if showingCard { return "已记下，开始核对" }
        if creating && card == nil { return "生成恢复密钥" }
        return "导出加密备份"
    }

    private var allowed: Bool {
        if busy { return feedback && !progress.isCancelled }
        if !writing { return !password.isEmpty }
        if book.days.isEmpty { return false }
        if creating { return !confirming || RecoveryCode.normalized(password).count == 4 }
        return RecoveryCode(parsing: password) != nil
    }

    private var hint: String {
        if repaired != nil { return "仅补回本机仍引用且能核对一致的缺失附件。已有原件、日记和封存记录保持原样。" }
        if mode == .restore { return "仅补入空缺的日期。有差异时保留本机原文。" }
        if mode == .verify { return "核对整份备份中的日记和附件，不写入本机日记库。" }
        if showingCard { return "只展示这一次。请另行保存，换机恢复和重设日记密码都用它。" }
        if confirming { return "请输入指定组的四个字符。" }
        if creating { return "新备份与应用锁共用一把恢复密钥。换机时，先验证原备份即可沿用原密钥。" }
        return "备份包含日记和原始媒体。请输入或粘贴八组恢复密钥。"
    }

    var body: some View {
        Form {
            if repaired == nil {
                GlassSegments(name: "备份方式", options: Mode.allCases, selected: mode,
                              title: \.rawValue) { value in
                    guard value != mode else { return }
                    book.endEditing()
                    clear()
                    mode = value
                }
                .listRowBackground(Color.clear)
                .disabled(busy)
            }
            // The key, its confirmation and the secure field share a footprint.
            // Change only the contents of this row, not the Form or drawer geometry.
            Section {
                // A moving secure field can outlive its list cell in UIKit. Switch the
                // row atomically so the secret never overlaps the next prompt, even for one frame.
                input
                    .frame(maxWidth: .infinity, minHeight: fieldHeight)
                    .transition(.identity)
                    .transaction { $0.animation = nil; $0.disablesAnimations = true }
            } footer: {
                Text(hint).fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: noteHeight, alignment: .topLeading)
            }
            .disabled(busy)

            Button(action: proceed) {
                HStack {
                    Text(title)
                    Spacer()
                    Color.clear.frame(width: 20, height: 20).overlay {
                        if phase == .showingProgress {
                            TransferIndicator(waiting: request != nil, progress: progress)
                        }
                    }
                }
            }
            .accessibilityIdentifier("backup.proceed")
            .disabled(!allowed)
        }
        .privacySensitive()
        .navigationTitle(repaired == nil ? "加密备份与恢复" : "补回缺失附件")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("更换恢复密钥", isPresented: $replace) {
            Button("生成新密钥") { generate(replacing: true) }
            Button("取消", role: .cancel) {}
        } message: { Text("已有备份仍需原密钥或原密码。新备份保存成功后，本机才会改用新密钥。") }
        .modifier(TransferProgress(busy: busy, phase: $phase, request: $request, message: $message,
                                   anticipatedType: writing ? (book.days.isEmpty ? nil : .folder) : backupType,
                                   didOpen: { transfer(from: $0) },
                                   didExport: finishBackup,
                                   adopt: adoption.map { id in { adopt(id) } }))
        .onAppear { if !measuring, book.ownsSettings { lock.settingUp = true } }
        .onChange(of: lock.revision) { cancel(); clear(); message = nil }
        .onDisappear {
            guard !measuring else { return }
            if book.ownsSettings { lock.settingUp = false }
            if request == nil { cancel(); clear() }
        }
    }

    @ViewBuilder private var input: some View {
        if let card, showingCard {
            RecoveryKeyRows(card: card).foregroundStyle(.tint)
        } else if let card, confirming {
            secret("第 \(card.challenge + 1) 组")
        } else if creating {
            Text("完整备份包含所有日记和原始媒体。")
                .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack {
                secret(writing ? "恢复密钥" : "恢复密钥或旧备份密码")
                if writing && !lock.enabled {
                    Button("更换密钥") { replace = true }
                        .buttonStyle(.borderless).font(.footnote)
                }
            }
        }
    }

    private func secret(_ title: String) -> some View {
        SecureField(title, text: $password)
            .textContentType(confirming ? nil : .password)
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .accessibilityIdentifier("backup.password")
    }

    private func clear() {
        password = ""
        card = nil
        confirming = false
        replacingKey = false
        adoption = nil
    }

    private func cancel() {
        progress.cancel()
        operation?.cancel()
    }

    private func generate(replacing: Bool = false) {
        book.endEditing()
        clear()
        replacingKey = replacing
        card = RecoveryCard(RecoveryCode())
    }

    private func proceed() {
        guard request == nil else { return }
        if busy { cancel(); return }
        book.endEditing()
        if !writing { request = .open(backupType) }
        else if creating && card == nil { generate() }
        else if showingCard { confirming = true }
        else { transfer(from: nil) }
    }

    private func adopt(_ fingerprint: Data) {
        guard !busy, adoption == fingerprint, book.ownsSettings else { return }
        let ticket = lock.revision
        adoption = nil
        operation = Task {
            defer { operation = nil }
            guard ticket == lock.revision else { return }
            do { try await lock.registerBackupKey(fingerprint) }
            catch { if !Task.isCancelled, ticket == lock.revision { message = error.localizedDescription } }
        }
    }

    private func finishBackup(_ pending: PendingExport, _ result: FilePickerResult) {
        guard !busy, book.ownsSettings else { return }
        operation = Task {
            defer { operation = nil }
            if let report = await pending.finishBackup(result, for: lock) { message = report }
        }
    }

    private func transfer(from input: URL?) {
        guard !busy, request == nil, lock.status == .open, !password.isEmpty, let access = lock.access.openID else { return }
        adoption = nil
        progress = Progress(totalUnitCount: -1)
        let ticket = lock.revision
        operation = Task {
            defer { operation = nil }
            do {
                if let input {
                    var result: String
                    var fingerprint: Data?
                    if mode == .verify && repaired == nil {
                        let report = try await book.store.verifyBackup(input, password: password, progress: progress)
                        result = "验证通过。共 \(report.days) 天、\(report.attachments) 份原始附件。"
                        fingerprint = report.recoveryFingerprint
                    } else {
                        let report = try await book.sync.whileRestoring {
                            try await book.store.restore(input, password: password, progress: progress,
                                                         repairOnly: repaired != nil)
                        }
                        if let repaired {
                            result = report.repairMessage
                            if let usage = try? await book.store.storageUsage() { repaired(usage) }
                        } else {
                            try await book.refresh(afterLibraryChange: true)
                            result = report.message
                            fingerprint = report.recoveryFingerprint
                        }
                    }
                    guard !Task.isCancelled, lock.revision == ticket else { return }
                    clear()
                    if !lock.hasRecoveryKey, let fingerprint {
                        adoption = fingerprint
                        result += "\n可将这把密钥用于本机应用锁和新备份。"
                    }
                    message = result
                } else {
                    let key: RecoveryCode
                    if let card {
                        guard RecoveryCode.normalized(password) == card.groups[card.challenge],
                              let code = RecoveryCode(parsing: card.groups.joined()) else { throw LockIssue.wrongGroup }
                        key = code
                    } else {
                        key = try await lock.backupKey(password)
                    }
                    let delivery = BackupDelivery(accessID: access, fingerprint: card == nil ? nil : key.fingerprint,
                                                  replacing: replacingKey)
                    let item = try await book.store.backup(password: key.compact, progress: progress)
                    let pending = PendingExport(item, revision: ticket, backup: delivery)
                    guard !Task.isCancelled, !progress.isCancelled, book.ownsSettings,
                          delivery.isCurrent(for: lock, revision: ticket) else { return }
                    clear()
                    request = .export(pending)
                }
            } catch is CancellationError {}
            catch {
                guard !Task.isCancelled, ticket == lock.revision else { return }
                switch error {
                case JournalFailure.unavailableMedia, JournalFailure.invalid, is DecodingError:
                    message = writing ? "有日记或原件未通过检查。请在「本机储存空间」检查完整性。"
                        : "日记或原件未通过核对。已有内容已保留。"
                default:
                    message = error.localizedDescription
                }
            }
        }
    }
}

enum ExportRange: String, CaseIterable, Identifiable {
    case all = "全部"
    case single = "单篇"
    case span = "日期范围"
    case multiple = "多选"
    var id: Self { self }

    // Notebook.days is newest first. Both the button and the export use the
    // same inclusive bounds, even when neither endpoint has an entry.
    private func span(in days: [Day], from start: Date, to end: Date) -> ArraySlice<Day> {
        let low = Day(min(start, end)), high = Day(max(start, end))
        func boundary(skipping: (Day) -> Bool) -> Int {
            var left = days.startIndex, right = days.endIndex
            while left < right {
                let middle = left + (right - left) / 2
                if skipping(days[middle]) { left = middle + 1 }
                else { right = middle }
            }
            return left
        }
        let first = boundary { $0 > high }, end = boundary { $0 >= low }
        return days[first..<end]
    }

    func hasSelection(in days: [Day], chosen: Set<Day>, from start: Date, to end: Date) -> Bool {
        switch self {
        case .all: !days.isEmpty
        case .single, .multiple: !chosen.isEmpty && !days.isEmpty
        case .span: !span(in: days, from: start, to: end).isEmpty
        }
    }

    func selection(in days: [Day], chosen: Set<Day>, from start: Date, to end: Date) -> Set<Day> {
        switch self {
        case .all: return Set(days)
        case .single: return Set(chosen.intersection(days).sorted().prefix(1))
        case .multiple: return chosen.intersection(days)
        case .span: return Set(span(in: days, from: start, to: end))
        }
    }
}

struct ExportPanel: View {
    let book: Notebook
    @Environment(PrivacyLock.self) private var lock
    @Environment(\.measuringDrawer) private var measuring
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var kind = ExportKind.text
    @State private var range = ExportRange.all
    @State private var chosen = Set<Day>()
    @State private var start = Date()
    @State private var end = Date()
    @State private var operation: Task<Void, Never>?
    @State private var progress = Progress(totalUnitCount: -1)
    @GestureState private var pressingStop = false
    @State private var heldFile: PendingExport?
    @State private var request: FileRequest?
    @State private var phase = TransferPhase.idle
    @State private var message: String?

    private var busy: Bool { operation != nil || heldFile != nil }
    private var feedback: Bool { busy && phase == .showingProgress }

    private func cancel() {
        operation?.cancel()
        progress.cancel()
        heldFile?.discard()
        heldFile = nil
    }

    private func export() {
        if busy {
            if feedback { cancel() }
            return
        }
        guard request == nil, lock.status == .open, !lock.inBackground else { return }
        let selected = range.selection(in: book.days, chosen: chosen, from: start, to: end)
        guard !selected.isEmpty else { return }
        let ticket = lock.revision
        let tracking = Progress(totalUnitCount: -1)
        progress = tracking
        operation = Task { [kind] in
            defer { operation = nil }
            do {
                let file = try await book.store.export(kind, days: selected, progress: tracking)
                let pending = PendingExport(file, revision: ticket)
                guard !Task.isCancelled, lock.revision == ticket, lock.status == .open, !lock.inBackground else { return }
                // A tap can start on Stop and end after the last write.
                // Don't present Files underneath the user's finger.
                if pressingStop { heldFile = pending }
                else { request = .export(pending) }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, lock.revision == ticket else { return }
                message = error.localizedDescription
            }
        }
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
            options.allowsHitTesting(!busy).accessibilityHidden(busy)
        }
        .onAppear {
            start = book.days.last?.date() ?? .now
            end = book.days.first?.date() ?? .now
        }
        .onChange(of: book.days) {
            if !chosen.isEmpty { chosen.formIntersection(book.days) }
        }
        .navigationTitle("导出日记")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { exportButton }
        }
        .modifier(TransferProgress(busy: busy, phase: $phase, request: $request, message: $message,
                                   anticipatedType: book.days.isEmpty ? nil : .folder))
        .onChange(of: pressingStop) {
            // A completed tap cancels. Sliding off the button releases the file.
            guard !pressingStop, let heldFile else { return }
            self.heldFile = nil
            request = .export(heldFile)
        }
        .onChange(of: lock.revision) {
            guard !measuring else { return }
            cancel()
            message = nil
        }
        .onDisappear {
            // A presented Files sheet can also hide its source view.
            if !measuring, request == nil { cancel() }
        }
    }

    @ViewBuilder private var options: some View {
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
                        DayOption(day: day, multiple: range == .multiple, chosen: $chosen)
                    }
                }
            }
        }
    }

    // Read the binding in each displayed row, not while building the list.
    private struct DayOption: View {
        let day: Day
        let multiple: Bool
        @Binding var chosen: Set<Day>

        var body: some View {
            let checked = chosen.contains(day)
            Button {
                if !multiple { chosen = [day] }
                else if checked { chosen.remove(day) }
                else { chosen.insert(day) }
            } label: {
                HStack {
                    Text(day.description).foregroundStyle(.primary).font(.custom("Georgia", size: 17))
                    Spacer()
                    if checked { Image(systemName: "checkmark") }
                }.contentShape(Rectangle())
            }
            .accessibilityAddTraits(checked ? .isSelected : [])
        }
    }

    private var canExport: Bool {
        if busy { return !progress.isCancelled }
        return range.hasSelection(in: book.days, chosen: chosen, from: start, to: end)
    }

    private var exportButton: some View {
        Button(action: export) {
            ZStack {
                Image(systemName: "square.and.arrow.up").opacity(phase == .showingProgress ? 0 : 1)
                if phase == .showingProgress {
                    TransferIndicator(waiting: request != nil, progress: progress)
                        .tint(Color(uiColor: .systemBackground))
                    if feedback {
                        Image(systemName: "stop.fill").font(.system(size: 8))
                            .foregroundStyle(Color(uiColor: .systemBackground))
                    }
                }
            }
        }
        .buttonStyle(.glassProminent).buttonBorderShape(.circle)
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .updating($pressingStop) { _, pressed, _ in pressed = feedback })
        .accessibilityElement(children: .combine)
        .accessibilityLabel(feedback ? "取消导出" : "导出")
        .accessibilityAddTraits(.isButton)
        .disabled(!canExport)
        .accessibilityIdentifier("export.go")
    }
}
