import AppKit
import DiaryDomain
import SwiftUI
import UniformTypeIdentifiers

struct DesktopTransferPanel: View {
    let store: JournalStore
    let sync: FolderSync
    let privacy: PrivacyLock
    let job: DesktopLibraryJob
    let exporting: Bool
    let refresh: @MainActor () async -> Void

    @State private var answer = ""
    @State private var card: RecoveryCard?
    @State private var checking = false
    @State private var replacing = false
    @State private var replaceApproved = false
    @State private var input: URL?
    @State private var fingerprint: Data?
    @State private var days: [Day] = []
    @State private var loaded = false
    @State private var first = Date.now
    @State private var last = Date.now
    @State private var chosen: Set<Day>?
    @State private var selecting = false
    @State private var kind = ExportKind.text

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if exporting { exportOptions }
            else if let input { archive(input) }
            else { backup }
        }
        .task { if exporting { await loadDates() } }
        .onDisappear { clear() }
        .onChange(of: privacy.revision) { _, _ in clear() }
        .onChange(of: answer) { _, value in if !value.isEmpty { fingerprint = nil } }
    }

    private func clear() {
        answer = ""
        card = nil
        checking = false
        replaceApproved = false
        input = nil
        fingerprint = nil
    }

    @ViewBuilder private var backup: some View {
        if let card, !checking {
            Text("请按顺序另存恢复密钥").font(.title3)
            Text("它用于加密备份和应用锁，只显示这一次。文件夹同步另有密钥。")
            DesktopKeyGroups(groups: card.groups)
            HStack(spacing: 20) {
                Button("已记下，开始核对") { checking = true }
                    .foregroundStyle(WritingInk.gold)
                Button("取消") { clear() }
            }
        } else {
            Text("加密备份").font(.title3)
            if let card {
                DesktopSecret(prompt: "请输入第 \(card.challenge + 1) 组", answer: $answer)
                    .accessibilityIdentifier("backup.password")
                    .onSubmit { writeBackup() }
            } else if privacy.hasRecoveryKey {
                DesktopSecret(prompt: "输入完整的恢复密钥", answer: $answer)
                    .accessibilityIdentifier("backup.password")
                    .onSubmit { writeBackup() }
            } else {
                Text("将日记和原件一起保存为 .diary 文件。首次备份需要先保存恢复密钥。")
            }
            HStack(spacing: 20) {
                if privacy.hasRecoveryKey || card != nil {
                    Button("保存备份…") { writeBackup() }
                        .foregroundStyle(WritingInk.gold)
                        .disabled(answer.isEmpty)
                        .accessibilityIdentifier("backup.proceed")
                    if card != nil { Button("取消") { clear() } }
                    else if !privacy.enabled {
                        Button("更换密钥…") { replacing = true }
                            .confirmationDialog("更换备份恢复密钥？", isPresented: $replacing) {
                                Button("生成新密钥") { makeCard(replacing: true) }
                            } message: {
                                Text("成功保存后，新备份将使用新密钥。旧备份仍需要原来的密钥。")
                            }
                    }
                } else {
                    Button("生成恢复密钥") { makeCard() }.foregroundStyle(WritingInk.gold)
                }
                Spacer()
                if card == nil {
                    Button("打开备份…") {
                        job.start(privacy) { _ in
                            let url = try await job.open("选择要核对或恢复的 .diary 备份", backup: true)
                            clear()
                            input = url
                            return nil
                        }
                    }
                    .accessibilityIdentifier("backup.open")
                }
            }
            if card == nil {
                Button("检查本机原件") {
                    job.start(privacy) { progress in
                        try await store.checkLibrary(progress: progress).message
                    }
                }
                .font(.callout)
            }
        }
    }

    private func makeCard(replacing: Bool = false) {
        clear()
        replaceApproved = replacing
        job.message = nil
        card = RecoveryCard(RecoveryCode())
    }

    private func writeBackup() {
        guard !answer.isEmpty else { return }
        let revision = privacy.revision
        job.start(privacy) { progress in
            guard privacy.revision == revision, let access = job.accessID else { throw CancellationError() }
            let key: RecoveryCode
            if let card {
                guard RecoveryCode.normalized(answer) == card.groups[card.challenge],
                      let code = RecoveryCode(parsing: card.groups.joined()) else { throw LockIssue.wrongGroup }
                key = code
            } else { key = try await privacy.backupKey(answer) }
            answer = ""
            let delivery = BackupDelivery(accessID: access, fingerprint: card == nil ? nil : key.fingerprint,
                                          replacing: replaceApproved)
            let file = try await store.backup(password: key.compact, progress: progress)
            try await deliver(file)
            guard let report = await delivery.saved(using: privacy, revision: revision) else { return nil }
            clear()
            return report
        }
    }

    @ViewBuilder private func archive(_ url: URL) -> some View {
        HStack {
            Text(url.lastPathComponent).font(.title3).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("返回") { clear(); job.message = nil }
        }
        Text("恢复只补入缺少的日记。若只缺照片、录音或手绘，可单独补回原件。")
        DesktopSecret(prompt: "输入恢复密钥或旧备份密码", answer: $answer)
            .accessibilityIdentifier("backup.password")
            .onSubmit { if !answer.isEmpty { read(url, repair: nil) } }
        HStack(spacing: 22) {
            Button("检查备份") { read(url, repair: nil) }
                .accessibilityIdentifier("backup.verify")
            Button("恢复日记") { read(url, repair: false) }.foregroundStyle(WritingInk.gold)
                .accessibilityIdentifier("backup.restore")
            Button("只补回原件") { read(url, repair: true) }
                .accessibilityIdentifier("backup.repair")
        }
        .disabled(answer.isEmpty)
        if let fingerprint, !privacy.hasRecoveryKey {
            Button("以后用这把恢复密钥备份") {
                job.start(privacy) { _ in
                    try await privacy.registerBackupKey(fingerprint)
                    clear()
                    return "已登记恢复密钥。"
                }
            }
        }
    }

    private func read(_ url: URL, repair: Bool?) {
        fingerprint = nil
        job.start(privacy) { progress in
            let password = answer
            guard let repair else {
                let report = try await store.verifyBackup(url, password: password, progress: progress)
                fingerprint = report.recoveryFingerprint
                return "校验通过，共 \(report.days) 天、\(report.attachments) 份原件。"
            }
            let report = try await sync.whileRestoring {
                try await store.restore(url, password: password, progress: progress, repairOnly: repair)
            }
            answer = ""
            fingerprint = report.recoveryFingerprint
            await refresh()
            return repair ? report.repairMessage : report.message
        }
    }

    private var selection: Set<Day> {
        if let chosen { return chosen }
        let start = Day(first), end = Day(last)
        return Set(days.filter { $0 >= start && $0 <= end })
    }

    // Only editing a date should switch from individual choices to the whole range.
    private func rangeDate(_ date: Binding<Date>) -> Binding<Date> {
        Binding(get: { date.wrappedValue }, set: { value in
            guard date.wrappedValue != value else { return }
            date.wrappedValue = value
            chosen = nil
        })
    }

    @ViewBuilder private var exportOptions: some View {
        Text("导出日记").font(.title3)
        if let earliest = days.last?.date(), let latest = days.first?.date() {
            let dates = selection
            HStack(spacing: 12) {
                DatePicker("从", selection: rangeDate($first), in: earliest...max(earliest, last), displayedComponents: .date)
                DatePicker("至", selection: rangeDate($last), in: min(first, latest)...latest, displayedComponents: .date)
                Spacer()
                Button(chosen == nil ? "逐日选择…" : "已选 \(dates.count) 天…") { selecting = true }
                    .popover(isPresented: $selecting) { dayList }
                    .accessibilityIdentifier("export.range")
                if chosen != nil { Button("按日期") { chosen = nil } }
            }
            .datePickerStyle(.field)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Picker("格式", selection: $kind) {
                    ForEach(ExportKind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu).fixedSize()
                .accessibilityIdentifier("export.kind")
                Spacer()
                Button("导出 \(dates.count) 天…") {
                    job.start(privacy) { progress in
                        let file: TransferFile
                        do {
                            file = try await store.export(kind, days: dates, progress: progress)
                        } catch let change as ExportSelectionChanged {
                            guard !Task.isCancelled, let ticket = job.accessID,
                                  privacy.access.openID == ticket else { throw CancellationError() }
                            showDates(change.availableDays)
                            chosen = []
                            return change.localizedDescription
                        }
                        try await deliver(file)
                        return "已导出 \(dates.count) 天的日记。"
                    }
                }
                .foregroundStyle(WritingInk.gold)
                .disabled(dates.isEmpty)
                .accessibilityIdentifier("export.go")
            }
            Text("导出的内容未经加密，请选择安全的位置。").font(.callout)
        } else if loaded {
            Text("还没有可以导出的日记。")
        }
    }

    private func loadDates() async {
        do {
            let dates = try await store.days()
            guard !Task.isCancelled else { return }
            showDates(dates)
        } catch { if !Task.isCancelled { job.message = "暂时无法读取日记日期。" } }
    }

    private func showDates(_ dates: [Day]) {
        if let start = dates.last, let end = dates.first { first = start.date(); last = end.date() }
        days = dates
        loaded = true
    }

    private var dayList: some View {
        let current = selection
        return VStack {
            HStack {
                Button("全选") { chosen = Set(days) }
                Spacer()
                Button("清空") { chosen = [] }
            }
            ScrollView {
                LazyVStack {
                    ForEach(days, id: \.self) { day in
                        Button {
                            if chosen == nil { chosen = current }
                            if chosen?.remove(day) == nil { chosen?.insert(day) }
                        } label: {
                            HStack {
                                Text(day.description).monospacedDigit()
                                Spacer()
                                if current.contains(day) { Image(systemName: "checkmark") }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(current.contains(day) ? .isSelected : [])
                    }
                }
            }
        }
        .frame(width: 165, height: 245)
        .padding(16)
    }

    private func deliver(_ file: TransferFile) async throws {
        defer { file.discardInBackground() }
        let session = privacy.access, progress = job.progress
        guard let ticket = job.accessID, session.openID == ticket else { throw CancellationError() }
        let source = file.file
        let destination: URL
        if source.hasDirectoryPath {
            destination = try await job.open("将在所选位置新建「\(source.lastPathComponent)」文件夹")
        } else {
            let picker = NSSavePanel()
            picker.nameFieldStringValue = source.lastPathComponent
            picker.allowedContentTypes = [UTType(filenameExtension: source.pathExtension) ?? .data]
            picker.canCreateDirectories = true
            destination = try await job.present(picker)
        }
        let link = sync.link, library = store.folder
        nonisolated(unsafe) let coordinator = NSFileCoordinator()
        try await withTaskCancellationHandler {
            try await store.transferIO.run {
                let scope = destination.startAccessingSecurityScopedResource()
                defer { if scope { destination.stopAccessingSecurityScopedResource() } }
                let folder = source.hasDirectoryPath
                let target = folder ? destination.appending(path: source.lastPathComponent, directoryHint: .isDirectory) : destination
                try Self.checkOutput(target, library: library, link: link)
                let manager = FileManager.default
                var prior: LocalMediaStamp?
                if manager.fileExists(atPath: target.path) {
                    guard !folder else { throw CocoaError(.fileWriteFileExists) }
                    prior = try LocalMediaStamp(target)
                }

                // Stage on the destination volume so a provider never sees a partial
                // directory. Only the system Save panel can authorize replacing a file.
                let scratch = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                              appropriateFor: target, create: true)
                defer { try? manager.removeItem(at: scratch) }
                let staged = scratch.appending(path: source.lastPathComponent)
                guard session.openID == ticket else { throw CancellationError() }
                try Self.stage(source, at: staged, session: session)
                try Task.checkCancellation()
                var failure: NSError?
                var result: Result<Void, Error>?
                coordinator.coordinate(writingItemAt: target, options: folder ? [] : .forReplacing, error: &failure) { output in
                    result = Result {
                        guard target.standardizedFileURL.path == output.standardizedFileURL.path,
                              session.openID == ticket, progress?.isCancelled != true else { throw CancellationError() }
                        try Task.checkCancellation()
                        if let prior {
                            guard try LocalMediaStamp(output) == prior else { throw CocoaError(.fileWriteFileExists) }
                            _ = try manager.replaceItemAt(output, withItemAt: staged)
                        } else {
                            try manager.moveItem(at: staged, to: output)
                        }
                    }
                }
                if let result { return try result.get() }
                try Task.checkCancellation()
                if let failure { throw failure }
                throw CocoaError(.fileWriteUnknown)
            }
        } onCancel: { coordinator.cancel() }
    }

    private nonisolated static func stage(_ source: URL, at staged: URL, session: VaultSession) throws {
        try Task.checkCancellation()
        let manager = FileManager.default, scratch = staged.deletingLastPathComponent()
        if let device = try manager.attributesOfItem(atPath: source.path)[.systemNumber] as? NSNumber,
           let other = try manager.attributesOfItem(atPath: scratch.path)[.systemNumber] as? NSNumber, device == other {
            try manager.moveItem(at: source, to: staged)
            return
        }
        // Across volumes moveItem can copy entire recordings without checking
        // for cancellation. Reuse the bounded stream with a revocable permit.
        let stream = MediaVault(directory: scratch, session: VaultSession(authorizedBy: session))
        func copy(_ item: URL, to target: URL) throws {
            try Task.checkCancellation()
            if try manager.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType == .typeDirectory {
                try manager.createDirectory(at: target, withIntermediateDirectories: false)
                for child in try manager.contentsOfDirectory(at: item, includingPropertiesForKeys: nil) {
                    try copy(child, to: target.appending(path: child.lastPathComponent))
                }
            } else {
                try stream.withInput(item) { size, read in
                    try stream.write(target, size: size, read: read)
                }
            }
        }
        try copy(source, to: staged)
    }

    private nonisolated static func checkOutput(_ target: URL, library: URL, link: FolderLink?) throws {
        let path = target.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        var excluded = [library]
        var stale = false
        if let link, let shared = try? URL(resolvingBookmarkData: link.bookmark, options: FolderLink.resolve,
                                           relativeTo: nil, bookmarkDataIsStale: &stale) { excluded.append(shared) }
        guard !excluded.contains(where: { path.starts(with: $0.resolvingSymlinksInPath().standardizedFileURL.pathComponents) }),
              !FileManager.default.fileExists(atPath: target.deletingLastPathComponent().appending(path: FolderVault.marker).path)
        else { throw CocoaError(.fileWriteNoPermission) }
    }
}
