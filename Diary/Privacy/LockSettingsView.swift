import SwiftUI

struct LockSettingsView: View {
    @Environment(PrivacyLock.self) private var lock

    var body: some View {
        CredentialPanel(initial: .settings)
            .id(lock.revision)
            .navigationTitle("应用锁")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { lock.settingUp = true }
            .onDisappear { lock.settingUp = false }
    }
}

enum LockAction {
    case settings, unlock, enable, change, disable, recover

    var title: String {
        switch self {
        case .settings: "面容 ID 与日记密码"
        case .unlock: "解锁日记"
        case .enable: "开启应用锁"
        case .change: "更改日记密码"
        case .disable: "关闭应用锁"
        case .recover: "重设日记密码"
        }
    }
}

struct CredentialPanel: View {
    @Environment(PrivacyLock.self) private var lock
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var action: LockAction
    @State private var kind = PasswordKind.sixDigits
    @State private var proof = ""
    @State private var password = ""
    @State private var repeated = ""
    @State private var answer = ""
    @State private var errorText = ""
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

    init(initial: LockAction) {
        self.initial = initial
        _action = State(initialValue: initial)
    }

    private var changesKey: Bool { action == .recover || action == .enable || action == .change }
    private var inDrawer: Bool { initial == .settings }

    var body: some View {
        GeometryReader { frame in
            ScrollView {
                VStack(spacing: inDrawer ? 19 : 23) {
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
                    step
                        .id(action)
                        .transition(stepTransition)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .padding(.horizontal, 32).padding(.vertical, inDrawer ? 20 : 28)
                // The drawer measures its content. Only the full-screen gate fills the viewport.
                .frame(maxWidth: .infinity, minHeight: inDrawer ? nil : frame.size.height)
                .disabled(lock.busy)
                .animation(inDrawer && !reduceMotion ? .smooth(duration: 0.3) : nil, value: action)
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
        .onAppear {
            if !inDrawer, let notice = lock.unlockNotice { errorText = notice }
        }
        .onDisappear {
            operationTask?.cancel()
            lock.discardChallenge()
        }
    }

    // Let the previous labels leave before the incoming form becomes legible.
    // The symbol and drawer remain in place as the content changes height.
    private var stepTransition: AnyTransition {
        guard inDrawer, !reduceMotion else { return .identity }
        return .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.20).delay(0.10)),
                           removal: .opacity.animation(.easeIn(duration: 0.09)))
    }

    private var step: some View {
        VStack(spacing: inDrawer ? 19 : 23) {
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
            if !errorText.isEmpty {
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
        if action != .enable {
            let title = action == .recover ? "恢复密钥" : (action == .change ? "原日记密码" : "日记密码")
            secret(title, text: $proof, input: .proof, kind: action == .recover ? .phrase : lock.kind)
        }
        if changesKey {
            GlassSegments(name: "密码类型", options: PasswordKind.allCases, selected: kind,
                          title: \.title) { kind = $0 }
                .onChange(of: kind) { _, _ in
                    password = ""
                    repeated = ""
                }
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
            case .enable, .change, .recover:
                let current: LockProof = action == .enable ? .firstSetup :
                    (action == .recover ? .recovery(proof) : .password(proof))
                card = try await lock.prepare(current, password: password, kind: kind)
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

    private var canProceed: Bool {
        if action == .recover {
            guard RecoveryCode.normalized(proof).count == 32 else { return false }
        } else if action != .enable && !lock.kind.accepts(proof) { return false }
        return !changesKey || (kind.accepts(password) && password == repeated)
    }

    private func recovery(_ code: RecoveryCard) -> some View {
        VStack(spacing: 22) {
            Text(action == .enable
                 ? "只展示这一次。请按顺序抄好，忘记密码时用于重设。"
                 : "请按顺序抄好新密钥。它只展示这一次，核对后原密钥失效。")
                .font(.subheadline).lineSpacing(5).foregroundStyle(.secondary)
            VStack(spacing: 12) {
                ForEach(0..<2, id: \.self) { row in
                    Text(code.groups[(row * 4)..<(row * 4 + 4)].joined(separator: " "))
                }
            }
            .font(.system(size: 19, weight: .regular, design: .monospaced))
            .minimumScaleFactor(0.7).lineLimit(1).foregroundStyle(moon)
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
