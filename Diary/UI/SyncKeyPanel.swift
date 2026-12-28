import SwiftUI

struct FolderSyncPanel: View {
    let book: Notebook
    @Environment(PrivacyLock.self) private var lock
    @Environment(\.measuringDrawer) private var measuring
    private var saved: Set<String> { sync.savedFolders }
    @State private var confirmingForget = false
    @State private var reviewing = false
    private var sync: FolderSync { book.sync }

    var body: some View {
        Form {
            if let request = sync.pairing, !measuring, book.ownsSettings {
                SyncKeyPanel(book: book, request: request).id(request.id)
            } else if let destination = sync.destination {
                Section {
                    FolderAddress(label: "同步文件夹", destination: destination)
                    Button { Task { await book.syncFolder(manual: true) } } label: {
                        HStack {
                            Text("现在同步")
                            Spacer()
                            if sync.running { ProgressView() }
                        }
                    }
                    .disabled(sync.running || sync.configuring)
                    .accessibilityIdentifier("folder.now")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let message = sync.message { Text(message) }
                        if let check = sync.checkSummary { Text(check) }
                        if let changes = sync.changeSummary { Text(changes) }
                        if sync.limited { Text("自动同步已暂停，仍可手动同步。") }
                    }
                }
                if sync.hasConflicts {
                    Button("核对异稿") { reviewing = true }
                        .disabled(sync.running || sync.configuring || !book.ownsSettings)
                        .accessibilityIdentifier("folder.review")
                }
                Section {
                    SyncFolderButton(book: book)
                    Button("关闭同步") { Task { await sync.stop() } }
                        .disabled(sync.configuring)
                        .accessibilityIdentifier("folder.stop")
                } footer: {
                    Text(destination.guidance + "更换或关闭同步会保留本机和原文件夹里的内容。")
                }
            } else {
                Section {
                    SyncFolderButton(book: book)
                    if !saved.isEmpty {
                        Button("忘记本机保存的同步密钥") { confirmingForget = true }
                            .disabled(sync.running || sync.configuring)
                            .confirmationDialog("忘记本机保存的 \(saved.count) 份同步密钥？",
                                                isPresented: $confirmingForget, titleVisibility: .visible,
                                                presenting: saved) { confirmed in
                                if confirmed.count > 1, let id = sync.lastFolder, confirmed.contains(id) {
                                    Button("仅忘记上次连接的文件夹", role: .destructive) {
                                        Task { await sync.forget([id]) }
                                    }
                                }
                                Button(confirmed.count > 1 ? "忘记全部同步密钥" : "忘记密钥", role: .destructive) {
                                    Task { await sync.forget(confirmed) }
                                }
                            } message: { _ in
                                Text("日记和文件夹都会保留。再次连接时需要另存的同步恢复密钥，请确认已妥善保管。")
                            }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let message = sync.message { Text(message) }
                        Text(FolderSync.setupGuide)
                    }
                }
                Section {
                    Text("开启后，日记和附件在本机加密，再与文件夹中的记录合并。修改和删除也会同步。")
                        .font(.subheadline).foregroundStyle(.secondary)
                } footer: {
                    Text("如需独立留存，请使用「加密备份与恢复」。")
                }
            }
        }
        .privacySensitive()
        .navigationTitle("文件夹同步")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $reviewing) {
            if book.ownsSettings, lock.status == .open, !lock.covered {
                WritingReviewPanel(sync: sync) {
                    do { try await book.refresh(afterLibraryChange: true) }
                    catch { book.notice = error.localizedDescription }
                    await book.syncFolder(manual: true)
                }
            }
        }
        .onChange(of: sync.pairing?.id, initial: true) { _, id in
            if !measuring, book.ownsSettings { lock.settingUp = id != nil }
        }
        .onChange(of: lock.status) { _, status in
            if status != .open { reviewing = false }
            if !measuring, book.ownsSettings, status != .open { sync.cancelPairing() }
        }
        .onDisappear {
            guard !measuring, book.ownsSettings else { return }
            lock.settingUp = false
            if sync.pairing != nil || sync.configuring { sync.cancelPairing() }
        }
    }
}

private struct FolderAddress: View {
    let label: String
    let destination: FolderSync.Destination

    var body: some View {
        LabeledContent(label) {
            VStack(alignment: .trailing, spacing: 3) {
                Text(destination.title).lineLimit(1).truncationMode(.middle)
                Text("目录编号 \(destination.number)").font(.caption).monospacedDigit()
            }
        }
    }
}

private struct SyncKeyPanel: View {
    let book: Notebook
    let request: FolderSync.Pairing
    @State private var answer = ""
    @State private var copied = false
    @State private var problem: String?
    @State private var confirming = false

    var body: some View {
        Section {
            if let origin = request.origin {
                FolderAddress(label: "原文件夹", destination: origin)
            }
            FolderAddress(label: request.changing ? "新文件夹" : "同步文件夹", destination: request.destination)
        } footer: {
            Text(request.explanation)
        }
        if let secret = request.creating, !copied {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(0..<4, id: \.self) { row in
                        Text(secret.groups[(row * 2)..<(row * 2 + 2)].joined(separator: "  "))
                            .font(.system(.body, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.65)
                    }
                }
                Button("已记下，开始核对") { copied = true }
                    .accessibilityIdentifier("folder.saved")
            } header: {
                Text("同步恢复密钥")
            } footer: {
                Text("请按顺序另存这八组字符，只显示这一次。新设备需要它，与应用锁和备份密钥各自独立。")
            }
        } else {
            Section {
                if !request.returning {
                    if request.creating != nil {
                        Text("请回填第 \(request.challenge + 1) 组的八个字符。")
                    } else {
                        Text("请输入首台设备上保存的八组同步恢复密钥。")
                    }
                    SecureField("同步恢复密钥", text: $answer)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("folder.key")
                        .onChange(of: answer) { problem = nil }
                }
                Button(request.action) {
                    confirming = true
                    Task {
                        defer { confirming = false }
                        do {
                            try await book.sync.confirm(request, input: answer)
                            answer = ""
                            await book.syncFolder(manual: true)
                        } catch is CancellationError {
                        } catch { problem = FolderSync.explanation(error) }
                    }
                }
                .disabled(confirming || book.sync.running ||
                          (!request.returning && RecoveryCode.normalized(answer).count != (request.creating == nil ? 64 : 8)))
                .accessibilityIdentifier("folder.confirm")
            } footer: {
                if book.sync.running { Text("正在完成原文件夹的同步。") }
                else if let problem { Text(problem) }
            }
        }
        Section {
            Button("取消") { book.sync.cancelPairing() }.disabled(confirming)
                .accessibilityIdentifier("folder.cancel")
        }
    }
}
