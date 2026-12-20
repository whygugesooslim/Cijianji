import SwiftUI

struct RecoveryKeyRows: View {
    let card: RecoveryCard

    var body: some View {
        VStack(spacing: 12) {
            ForEach(0..<2, id: \.self) { row in
                Text(card.groups[(row * 4)..<(row * 4 + 4)].joined(separator: " "))
                    .accessibilityIdentifier("recovery.row.\(row)")
            }
        }
        .font(.system(size: 19, weight: .regular, design: .monospaced))
        .minimumScaleFactor(0.7).lineLimit(1)
        .privacySensitive()
    }
}

struct LockSettingsView: View {
    @Environment(PrivacyLock.self) private var lock
    @Environment(\.measuringDrawer) private var measuring

    var body: some View {
        CredentialPanel(initial: .settings)
            .id(lock.revision)
            .navigationTitle("应用锁")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if !measuring { lock.settingUp = true } }
            .onDisappear { if !measuring { lock.settingUp = false } }
    }
}

enum LockAction {
    case settings, unlock, enable, change, disable, recover, replace

    var title: String {
        switch self {
        case .settings: "面容 ID 与日记密码"
        case .unlock: "解锁日记"
        case .enable: "开启应用锁"
        case .change: "更改日记密码"
        case .disable: "关闭应用锁"
        case .recover: "重设日记密码"
        case .replace: "更换恢复密钥"
        }
    }
}

struct CredentialPanel: View {
    @Environment(PrivacyLock.self) private var lock
    @Environment(\.measuringDrawer) private var measuring
    @Environment(\.drawerHasKeyboard) private var drawerHasKeyboard
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var action: LockAction
    @State private var kind = PasswordKind.sixDigits
    @State private var proof = ""
    @State private var password = ""
    @State private var repeated = ""
    @State private var answer = ""
    @State private var errorText: String
    @State private var waitSeconds: Int
    @State private var card: RecoveryCard?
    @State private var challenge: Int?
    @State private var operationTask: Task<Void, Never>?
    @FocusState private var focus: Field?
    private let initial: LockAction
    private var moon: Color {
        scheme == .dark ? Color(red: 0.99, green: 0.91, blue: 0.75) : Color(uiColor: .diaryAccent)
    }
    private var backdrop: [Color] {
        scheme == .dark
            ? [Color(red: 0.095, green: 0.12, blue: 0.16), Color(red: 0.024, green: 0.029, blue: 0.042)]
            : [Color(red: 0.96, green: 0.93, blue: 0.88), Color(uiColor: .systemBackground)]
    }
    private enum Field { case proof, password, repeated, answer }

    init(initial: LockAction, notice: String? = nil, retryIn: Int = 0) {
        self.initial = initial
        _action = State(initialValue: initial)
        _errorText = State(initialValue: notice ?? "")
        _waitSeconds = State(initialValue: retryIn)
    }

    private var asksForCard: Bool { action == .recover || (action == .enable && lock.hasRecoveryKey) }
    private var changesKey: Bool { action == .recover || action == .enable || action == .change }
    private var inDrawer: Bool { initial == .settings }
    // Fold the margins, leaving the type, field and button sizes unchanged.
    private var compact: Bool { inDrawer && drawerHasKeyboard && changesKey && card == nil && challenge == nil }
    private var spacing: CGFloat { compact ? 9 : (inDrawer ? 19 : 23) }

    var body: some View {
        GeometryReader { frame in
            ScrollView {
                VStack(spacing: spacing) {
                    Image(systemName: card != nil || challenge != nil ? "key" : "faceid")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(LinearGradient(colors: [.primary, moon, moon.opacity(0.78)],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(height: 46)
                        .background {
                            if let halo = SkyArt.halo {
                                Image(decorative: halo, scale: 1).resizable()
                                    .frame(width: 162, height: 134).opacity(0.16)
                            }
                        }
                        .accessibilityHidden(true)
                    if let progress = lock.conversion {
                        Text("正在转换并校验日记和附件").font(.headline)
                        ProgressView(progress)
                            .progressViewStyle(.linear)
                            .accessibilityIdentifier("lock.progress")
                        Button("取消转换") { lock.cancelConversion() }
                            .buttonStyle(.glass).controlSize(.large)
                            .accessibilityIdentifier("lock.cancelConversion")
                    } else {
                        ZStack(alignment: .top) {
                            step
                                .frame(maxWidth: .infinity)
                                .id(action)
                                .transition(stepTransition(width: frame.size.width))
                        }
                        .disabled(lock.busy)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .padding(.horizontal, 32).padding(.vertical, compact ? 8 : (inDrawer ? 20 : 28))
                // The drawer measures its content. Only the full-screen gate fills the viewport.
                .frame(maxWidth: .infinity, minHeight: inDrawer ? nil : frame.size.height)
                .animation(inDrawer && !reduceMotion ? .smooth(duration: 0.3) : nil, value: action == initial)
                .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: compact)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background {
            if !inDrawer {
                RadialGradient(colors: backdrop,
                               center: .top, startRadius: 0, endRadius: 550).ignoresSafeArea()
            }
        }
        .foregroundStyle(Color.primary.opacity(0.95))
        .tint(moon)
        .privacySensitive()
        .task(id: lock.retryDate) {
            guard !measuring else { return }
            waitSeconds = lock.waitSeconds
            while waitSeconds > 0, !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                waitSeconds = lock.waitSeconds
            }
        }
        .onDisappear {
            guard !measuring else { return }
            operationTask?.cancel()
            lock.discardChallenge()
        }
    }

    // Travel the entire drawer width under the Face ID symbol. The text
    // column is narrower and would leave controls visible at either edge.
    private func stepTransition(width: CGFloat) -> AnyTransition {
        guard inDrawer, !reduceMotion else { return .identity }
        return .offset(x: action == initial ? -width : width)
    }

    private var step: some View {
        VStack(spacing: spacing) {
            Text(card != nil || challenge != nil ? "恢复密钥" : action.title)
                .font(.system(size: 21, weight: .light, design: .serif)).tracking(2)
            if let card {
                recovery(card)
            } else if let challenge {
                Text("请回填第 \(challenge + 1) 组的四个字符。")
                    .font(.footnote).foregroundStyle(.secondary)
                secret("第 \(challenge + 1) 组", text: $answer, input: .answer, kind: .phrase)
                primary("确认", allowed: RecoveryCode.normalized(answer).count == 4) {
                    try await lock.confirm(answer)
                    reset(to: initial)
                }
            } else if action == .settings {
                options
            } else {
                form
            }
            if waitSeconds > 0, usesPassword {
                Text("请在 \(waitSeconds) 秒后再试。").font(.footnote).monospacedDigit()
            } else if !errorText.isEmpty {
                Text(errorText).foregroundStyle(moon).font(.footnote)
            }
            if action != initial {
                Button("返回") { reset(to: initial) }
                    .foregroundStyle(.secondary).font(.callout)
                    .accessibilityIdentifier("lock.back")
            }
        }
    }

    @ViewBuilder private var options: some View {
        Text(lock.enabled
             ? "本机日记和附件已加密。切出即遮挡，检测到锁屏或离开满一分钟后需重新验证。"
             : "本机日记和附件将加密，解锁需面容 ID 和独立密码。换机前请另存 .diary 备份。")
            .lineSpacing(5).font(.subheadline).foregroundStyle(.secondary)
        if lock.enabled {
            Button("更改日记密码") { reset(to: .change) }
                .buttonStyle(.glass).controlSize(.large)
            Button("更换恢复密钥") { reset(to: .replace) }.font(.callout)
            Button("关闭应用锁") { reset(to: .disable) }.font(.callout)
        } else {
            Button("开启应用锁") { reset(to: .enable) }
                .buttonStyle(.glass).controlSize(.large)
                .accessibilityIdentifier("lock.enable")
        }
    }

    @ViewBuilder private var form: some View {
        if action == .disable {
            Text("关闭后，本机日记和附件将仅由系统保护。").font(.footnote).foregroundStyle(.secondary)
        }
        if action == .replace {
            Text("核对新密钥后，应用锁和新备份会改用它。已有备份仍需原密钥或原密码。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if action != .enable || asksForCard {
            let title = asksForCard ? "恢复密钥" : (action == .change ? "原日记密码" : "日记密码")
            secret(title, text: $proof, input: .proof, kind: asksForCard ? .phrase : lock.kind)
        }
        if changesKey {
            GlassSegments(name: "密码类型", options: PasswordKind.allCases, selected: kind,
                          title: \.title) { kind = $0 }
                .onChange(of: kind) { old, new in
                    password = ""
                    repeated = ""
                    guard (old == .phrase) != (new == .phrase) else { return }
                    // Apply the new keyboard trait to the current field without
                    // resigning it or sending the user to the second field.
                    Task { @MainActor in
                        guard kind == new, focus == .password || focus == .repeated else { return }
                        UIApplication.shared.sendAction(#selector(UIResponder.reloadInputViews),
                                                        to: nil, from: nil, for: nil)
                    }
                }
            Text(kind.guidance).font(.footnote).foregroundStyle(.secondary)
            secret("新日记密码", text: $password, input: .password, kind: kind)
            secret("再输入一次", text: $repeated, input: .repeated, kind: kind)
            if !repeated.isEmpty && repeated != password {
                Text("两次密码不同").font(.caption).foregroundStyle(moon)
            }
        }
        primary(action == .unlock ? "验证面容并解锁" : "验证面容并继续", allowed: canProceed) {
            switch action {
            case .unlock:
                try await lock.unlock(password: proof)
            case .disable:
                try await lock.disable(password: proof)
                reset(to: initial)
            case .replace:
                card = try await lock.prepare(.password(proof), password: proof, kind: lock.kind, replacing: true)
                proof = ""
            case .enable, .change, .recover:
                let current: LockProof = action == .enable ? .firstSetup :
                    (action == .recover ? .recovery(proof) : .password(proof))
                card = try await lock.prepare(current, password: password, kind: kind, using: proof)
                if card == nil { reset(to: initial) }
                proof = ""
                password = ""
                repeated = ""
            case .settings:
                break
            }
        }
        if action == .unlock || action == .change || action == .disable {
            Button("忘记密码") { reset(to: .recover) }.foregroundStyle(.secondary).font(.callout)
        }
    }

    private var usesPassword: Bool { action == .unlock || action == .change || action == .disable || action == .replace }

    private var canProceed: Bool {
        if usesPassword, waitSeconds > 0 { return false }
        if asksForCard {
            guard RecoveryCode(parsing: proof) != nil else { return false }
        } else if action != .enable && !lock.kind.acceptsExisting(proof) { return false }
        return !changesKey || (kind.accepts(password) && password == repeated)
    }

    private func recovery(_ code: RecoveryCard) -> some View {
        VStack(spacing: 22) {
            Text("只展示这一次。请按顺序保存，用它重设日记密码和打开新备份。")
                .font(.subheadline).lineSpacing(5).foregroundStyle(.secondary)
            RecoveryKeyRows(card: code).foregroundStyle(moon)
            Button("已记下，开始核对") {
                challenge = code.challenge
                card = nil
                focus = .answer
            }
            .buttonStyle(.glass).controlSize(.large)
        }
    }

    private func secret(_ title: String, text: Binding<String>, input: Field, kind: PasswordKind) -> some View {
        SecureField(title, text: text)
            .focused($focus, equals: input)
            .keyboardType(kind == .phrase ? .default : .asciiCapableNumberPad)
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(moon.opacity(scheme == .dark ? 0.25 : 0.45)).frame(height: 0.5) }
            .accessibilityIdentifier("lock.\(input)")
            .onChange(of: text.wrappedValue) { _, value in
                if kind != .phrase {
                    let digits = value.filter { $0.isASCII && $0.isNumber }
                    let filtered = kind == .sixDigits ? String(digits.prefix(6)) : digits
                    if value != filtered { text.wrappedValue = filtered }
                }
                errorText = ""
            }
    }

    private func primary(_ title: String, allowed: Bool,
                         operation: @escaping @MainActor () async throws -> Void) -> some View {
        Button {
            focus = nil
            errorText = ""
            operationTask = Task {
                do { try await operation() }
                catch is CancellationError {}
                catch { errorText = error.localizedDescription }
            }
        } label: {
            if lock.busy { ProgressView() } else { Text(title) }
        }
        .buttonStyle(.glass).controlSize(.large).disabled(!allowed)
        .accessibilityIdentifier("lock.proceed")
    }

    private func reset(to destination: LockAction) {
        lock.discardChallenge()
        proof = ""
        password = ""
        repeated = ""
        answer = ""
        card = nil
        challenge = nil
        errorText = ""
        kind = .sixDigits
        focus = nil
        action = destination
    }
}
