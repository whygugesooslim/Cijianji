import SwiftUI

struct SyncKeyPanel: View {
    let book: Notebook
    let request: CloudSync.Pairing
    @Environment(PrivacyLock.self) private var lock
    @State private var answer = ""
    @State private var copied = false
    @State private var problem: String?
    @State private var confirming = false

    var body: some View {
        NavigationStack {
            Form {
                if let secret = request.creating, !copied {
                    Section {
                        Text("请按顺序保存下方八组字符。换机时用它接入同一份日记。它与应用锁和备份密码各自独立。")
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(0..<4, id: \.self) { row in
                                Text(secret.groups[(row * 2)..<(row * 2 + 2)].joined(separator: "  "))
                                    .font(.system(.body, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.65)
                            }
                        }
                        Button("已记下，开始核对") { copied = true }
                    } footer: {
                        Text("密钥仅展示这一次。所有设备和密钥都遗失后，云端副本将无法恢复。")
                    }
                } else {
                    Section {
                        if request.creating != nil {
                            Text("请回填第 \(request.challenge + 1) 组的八个字符。")
                        } else {
                            Text("请输入首台设备上保存的八组同步恢复密钥。")
                        }
                        SecureField("同步恢复密钥", text: $answer)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .onChange(of: answer) { problem = nil }
                        Button("确认并开启同步") {
                            confirming = true
                            Task {
                                defer { confirming = false }
                                do {
                                    try await book.sync.confirm(request, input: answer)
                                    answer = ""
                                    await book.updateCloud(manual: true)
                                } catch { problem = error.localizedDescription }
                            }
                        }
                        .disabled(confirming || RecoveryCode.normalized(answer).count != (request.creating == nil ? 64 : 8))
                    } footer: {
                        if let problem { Text(problem) }
                    }
                }
            }
            .navigationTitle("同步恢复密钥")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { book.sync.pairing = nil }.disabled(confirming)
                }
            }
        }
        .interactiveDismissDisabled(confirming)
        .privacySensitive()
        .onAppear { lock.settingUp = true }
        .onDisappear { lock.settingUp = false }
        .onChange(of: lock.status) { _, status in
            if status == .locked { answer = ""; book.sync.pairing = nil }
        }
    }
}
