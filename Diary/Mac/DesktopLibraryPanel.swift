import AppKit
import DiaryDomain
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct DesktopLibraryPanel: View {
    let store: JournalStore
    let sync: FolderSync
    let privacy: PrivacyLock
    let refresh: @MainActor () async -> Void

    private enum Page: String, CaseIterable { case folder = "文件夹同步", backup = "备份与恢复", export = "导出" }
    @Environment(\.dismiss) private var dismiss
    @State private var page = Page.folder
    @State private var job = DesktopLibraryJob()
    @State private var reviewing = false
    @State private var confirming = false
    @State private var answer = ""
    @State private var forgetting = Set<String>()
    @State private var stopping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 22) {
                ForEach(Page.allCases, id: \.self) { item in
                    Button(item.rawValue) {
                        guard item != page else { return }
                        job.message = nil
                        page = item
                    }
                    .foregroundStyle(page == item ? WritingInk.gold : WritingInk.moon.opacity(0.68))
                    .fontWeight(page == item ? .semibold : .regular)
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                    .disabled(job.busy || sync.pairing != nil)
                }
                Spacer()
                if job.busy || sync.pairing == nil {
                    Button(job.busy ? "取消" : "完成") {
                        if job.busy { job.cancel() } else { dismiss() }
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }
            VStack(alignment: .leading, spacing: 16) {
                if page == .folder {
                    if let request = sync.pairing { pairing(request) } else { folder }
                } else {
                    DesktopTransferPanel(store: store, sync: sync, privacy: privacy, job: job,
                                         exporting: page == .export, refresh: refresh)
                        .id(page)
                }
            }
            .disabled(job.busy)
            .frame(maxWidth: .infinity, minHeight: 168, alignment: .topLeading)
            status.frame(minHeight: 34, alignment: .topLeading)
        }
        .padding(30)
        .frame(width: 520, alignment: .leading)
        .background(WritingInk.paper)
        .foregroundStyle(WritingInk.moon)
        .tint(WritingInk.gold)
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .privacySensitive()
        .opacity(privacy.covered ? 0 : 1)
        .interactiveDismissDisabled(job.busy)
        .sheet(isPresented: $reviewing) {
            if privacy.status == .open, !privacy.covered {
                WritingReviewPanel(sync: sync) {
                    await refresh()
                    await synchronize()
                }
            }
        }
        .confirmationDialog("关闭这台 Mac 的同步？", isPresented: $stopping) {
            Button("关闭同步") { run { await sync.stop() } }
        } message: {
            Text("本机日记、同步密钥和文件夹内的数据都会保留。")
        }
        .confirmationDialog("忘记这台 Mac 上的同步密钥？", isPresented: Binding(
            get: { !forgetting.isEmpty }, set: { if !$0 { forgetting = [] } }
        ), presenting: forgetting) { ids in
            if ids.count > 1, let last = sync.lastFolder, ids.contains(last) {
                Button("仅忘记上次连接的文件夹", role: .destructive) { run { await sync.forget([last]) } }
            }
            Button("忘记 \(ids.count) 把密钥", role: .destructive) { run { await sync.forget(ids) } }
        } message: { _ in
            Text("以后重新连接需要手动输入同步恢复密钥。请先确认已在其他地方保存。")
        }
        .task { if !sync.enabled { await sync.prepareKeyOptions() } }
        .onChange(of: sync.pairing?.id) { _, _ in confirming = false; answer = "" }
        .onChange(of: privacy.revision) { _, _ in clear() }
        .onAppear { privacy.settingUp = true }
        .onDisappear { clear(); privacy.settingUp = false }
    }

    private func clear() {
        job.cancel()
        job.message = nil
        reviewing = false
        answer = ""
        if sync.pairing != nil || sync.configuring { sync.cancelPairing() }
    }

    private var status: some View {
        VStack(alignment: .leading) {
            if let progress = job.progress {
                HStack {
                    ProgressView().controlSize(.small)
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        Text(progress.totalUnitCount > 0 && progress.fractionCompleted < 1
                             ? progress.fractionCompleted.formatted(.percent) : "处理中…")
                            .monospacedDigit()
                    }
                }
                .accessibilityIdentifier("transfer.progress")
            } else if let text = job.message ?? (page == .folder ? sync.message : nil) {
                Text(DesktopLibraryJob.localize(text)).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func address(_ destination: FolderSync.Destination, prefix: String = "") -> some View {
        HStack {
            Text(prefix + destination.title).font(.title3).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text("目录编号 \(destination.number)").font(.callout).monospacedDigit().fixedSize()
                .foregroundStyle(WritingInk.moon.opacity(0.68))
        }
    }

    @ViewBuilder private var folder: some View {
        if let destination = sync.destination {
            address(destination)
            if sync.running {
                HStack {
                    Text("正在同步…")
                    if !job.busy { Button("停止本次同步") { sync.interrupt() } }
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    if let check = sync.checkSummary { Text(check) }
                    if let changes = sync.changeSummary { Text(changes) }
                }
            }
            if sync.limited { Text("自动同步已暂停，仍可手动同步。").font(.callout) }
            HStack(spacing: 22) {
                Button("现在同步") { update() }.foregroundStyle(WritingInk.gold)
                    .accessibilityIdentifier("folder.now")
                if sync.hasConflicts {
                    Button("核对暂缓的日记") { reviewing = true }.foregroundStyle(WritingInk.gold)
                        .accessibilityIdentifier("folder.review")
                }
                Spacer()
                Menu("更换同步文件夹") {
                    Button("加入已有同步…") { chooseFolder(.join) }
                    Button("创建同步…") { chooseFolder(.create) }
                    Divider()
                    Button("重新选择原文件夹…") { chooseFolder(.renew) }
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityIdentifier("folder.change")
                Menu("管理") {
                    Button("整理旧批次") { update(FolderCleanup(archive: nil)) }
                        .accessibilityIdentifier("folder.tidy")
                    if sync.canArchive {
                        Button("将未引用的加密附件移至其他文件夹…") {
                            run {
                                let url = try await job.open("选择独立的空文件夹，另存未引用的加密附件")
                                await synchronize(FolderCleanup(archive: url))
                            }
                        }
                    }
                    Divider()
                    Button("关闭同步…") { stopping = true }
                        .accessibilityIdentifier("folder.stop")
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            .disabled(sync.running || sync.configuring)
            Text(destination.guidance)
                .font(.callout).foregroundStyle(WritingInk.moon.opacity(0.68))
        } else {
            Text("在自己的设备间同步").font(.title3)
            Text(FolderSync.setupGuide)
                .lineSpacing(4)
            HStack(spacing: 20) {
                Button("创建同步…") { chooseFolder(.create) }.foregroundStyle(WritingInk.gold)
                    .accessibilityIdentifier("folder.create")
                Button("加入已有同步…") { chooseFolder(.join) }.foregroundStyle(WritingInk.gold)
                    .accessibilityIdentifier("folder.choose")
                if !sync.savedFolders.isEmpty {
                    Button("忘记本机同步密钥…") { forgetting = sync.savedFolders }
                }
            }
            .disabled(sync.running || sync.configuring)
        }
    }

    private func chooseFolder(_ intent: FolderIntent) {
        run {
            let url = try await job.open(intent == .create ? "选择专用空文件夹" : "选择已设置同步的文件夹")
            await sync.select(url, for: intent)
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        job.start(privacy, interrupt: { sync.interrupt() }) { _ in
            try await operation()
            return nil
        }
    }

    private func update(_ cleanup: FolderCleanup? = nil) {
        run { await synchronize(cleanup) }
    }

    private func synchronize(_ cleanup: FolderCleanup? = nil) async {
        await sync.update(manual: true, cleanup: cleanup) { await refresh() }
    }

    @ViewBuilder private func pairing(_ request: FolderSync.Pairing) -> some View {
        if let origin = request.origin { address(origin, prefix: "原文件夹  ") }
        address(request.destination, prefix: request.changing ? "新文件夹  " : "")
        Text(request.explanation).font(.callout).fixedSize(horizontal: false, vertical: true)
        if let key = request.creating, !confirming {
            Text("请按顺序另存同步恢复密钥，仅在此显示一次。它与备份恢复密钥分开使用。")
            DesktopKeyGroups(groups: key.groups)
        } else if request.returning {
            Text("这台 Mac 已保存此文件夹的密钥，可以重新连接。")
        } else {
            DesktopSecret(prompt: confirming ? "请输入第 \(request.challenge + 1) 组" : "输入完整的同步恢复密钥",
                          answer: $answer)
                .accessibilityIdentifier("folder.key")
                .onSubmit { connect(request) }
        }
        HStack(spacing: 20) {
            Button(request.creating != nil && !confirming ? "已记下，开始核对" : request.action) {
                if request.creating != nil && !confirming { confirming = true; return }
                connect(request)
            }
            .foregroundStyle(WritingInk.gold)
            .accessibilityIdentifier(request.creating != nil && !confirming ? "folder.saved" : "folder.confirm")
            .disabled(sync.running || (!request.returning && (request.creating == nil || confirming) && answer.isEmpty))
            Button("取消") { sync.cancelPairing(); job.message = nil }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("folder.cancel")
            if sync.running { Text("正在完成原文件夹的同步。").font(.callout) }
        }
    }

    private func connect(_ request: FolderSync.Pairing) {
        guard !sync.running, request.returning || !answer.isEmpty else { return }
        run {
            try await sync.confirm(request, input: answer)
            answer = ""
            await synchronize()
        }
    }
}

struct DesktopKeyGroups: View {
    let groups: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach([0, 4], id: \.self) { start in
                Text(groups.dropFirst(start).prefix(4).joined(separator: "   "))
            }
        }
        .font(.system(size: 15, design: .monospaced))
        .privacySensitive()
    }
}

struct DesktopSecret: View {
    let prompt: String
    @Binding var answer: String
    @FocusState private var focused: Bool

    var body: some View {
        SecureField(prompt, text: $answer)
            .textFieldStyle(.plain)
            .focused($focused)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                Rectangle().fill(WritingInk.gold.opacity(focused ? 0.65 : 0.18)).frame(height: 1)
            }
            .onAppear { focused = true }
    }
}

/// One cancellable panel or transfer. Never let a sheet outlive the unlocked session.
@MainActor @Observable
final class DesktopLibraryJob {
    var message: String?
    private(set) var progress: Progress?
    var busy: Bool { progress != nil }
    @ObservationIgnored private(set) var accessID: UUID?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private weak var host: NSWindow?
    @ObservationIgnored private var panel: NSSavePanel?
    @ObservationIgnored private var interrupt: (() -> Void)?

    func cancel() {
        progress?.cancel()
        task?.cancel()
        interrupt?()
        panel?.cancel(nil)
    }

    func start(_ privacy: PrivacyLock, interrupt: (() -> Void)? = nil,
               operation: @escaping @MainActor (Progress) async throws -> String?) {
        guard !busy, privacy.status == .open, !privacy.covered, let id = privacy.access.openID else { return }
        let ticket = privacy.revision, tracker = Progress(totalUnitCount: -1)
        accessID = id
        host = NSApp.keyWindow
        self.interrupt = interrupt
        progress = tracker
        message = nil
        task = Task {
            defer { progress = nil; task = nil; self.interrupt = nil; accessID = nil }
            do {
                try Task.checkCancellation()
                let result = try await operation(tracker)
                if ticket == privacy.revision { message = result }
            } catch is CancellationError {
            } catch {
                guard ticket == privacy.revision, !Task.isCancelled else { return }
                if error is FolderFailure || error is LockIssue || error is BackupCipher.Failure || error is BackupSourceIssue {
                    message = error.localizedDescription
                } else if case JournalFailure.unavailableMedia = error {
                    message = "原件暂时无法读取，请在「备份与恢复」检查本机原件。"
                } else if case JournalFailure.invalid = error {
                    message = "日记或原件未通过核对，已有内容已保留。"
                } else if case JournalFailure.busy = error {
                    message = "日记正在更新，请稍后重试。"
                } else if (error as? CocoaError)?.code == .fileWriteOutOfSpace {
                    message = "储存空间不足，请腾出空间后重试。"
                } else if (error as? CocoaError)?.code == .fileWriteFileExists {
                    message = "该位置已有同名内容，请另选位置。"
                } else if (error as? CocoaError)?.code == .fileWriteNoPermission {
                    message = "请在本机日记库与同步文件夹之外，选择有写入权限的位置。"
                } else {
                    message = "操作未完成，请检查文件是否完整、所选位置是否可读写。"
                }
            }
        }
    }

    static func localize(_ text: String) -> String {
        text == LockIssue.unavailable.localizedDescription
            ? "此间集无法访问这台 Mac 的钥匙串，请检查钥匙串是否解锁以及应用签名权限。"
            : text.replacingOccurrences(of: "「本机储存空间」检查完整性", with: "「备份与恢复」检查本机原件")
    }

    func open(_ prompt: String, backup: Bool = false) async throws -> URL {
        let picker = NSOpenPanel()
        picker.message = prompt
        picker.canChooseDirectories = !backup
        picker.canChooseFiles = backup
        picker.canCreateDirectories = !backup
        picker.allowsMultipleSelection = false
        if backup { picker.allowedContentTypes = [UTType(filenameExtension: "diary") ?? .data] }
        return try await present(picker)
    }

    func present(_ picker: NSSavePanel) async throws -> URL {
        try Task.checkCancellation()
        guard let window = host, window.isVisible else { throw CancellationError() }
        panel = picker
        defer { panel = nil }
        let response = await withCheckedContinuation { continuation in
            picker.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        try Task.checkCancellation()
        guard response == .OK, let url = picker.url else { throw CancellationError() }
        return url
    }
}
