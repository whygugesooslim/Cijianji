import SwiftUI
import UIKit

// Keep exactly the system's launch artwork until the first complete app frame.
// No entry, date or account data is available on this surface.
struct LaunchSurface: View {
    private struct Background: UIViewControllerRepresentable {
        func makeUIViewController(context: Context) -> UIViewController {
            let cover = UIStoryboard(name: SkyPlatform.largeScreen ? "LaunchPad" : "Launch", bundle: nil)
            let controller = cover.instantiateInitialViewController() ?? UIViewController()
            // The incoming sky can change the window's style before this cover
            // has faded out. Keep the launch artwork in its original appearance.
            controller.view.overrideUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
            return controller
        }
        func updateUIViewController(_ controller: UIViewController, context: Context) {}
    }

    var body: some View {
        Background().compositingGroup().ignoresSafeArea().accessibilityHidden(true)
    }
}

struct PrivacyGate: View {
    let windows: LibraryWindows
    @State private var id = UUID()
    @Environment(\.scenePhase) private var phase
    private var lock: PrivacyLock { windows.lock }
    private var covered: Bool { lock.covered || (phase != .active && (lock.enabled || lock.settingUp)) }
    private var handlesNotifications: Bool { windows.phases.keys.first == id }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            if lock.mounted {
                LibraryRoot(windows: windows, windowID: id)
                    .environment(lock)
                    .accessibilityHidden(covered)
                    .allowsHitTesting(!covered)
            } else {
                LockScreen(windows: windows, id: id)
            }
        }
        .background(CurtainHost(windows: windows, id: id, covered: lock.mounted && covered,
                                interactive: lock.status == .locked && phase == .active))
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            if handlesNotifications { lock.lockNow() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            guard handlesNotifications else { return }
            lock.protectedDataReturned(active: windows.front != nil)
            windows.startIfReady()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            if handlesNotifications { lock.leave(protectedData: UIApplication.shared.isProtectedDataAvailable) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            if handlesNotifications { lock.checkReturn(protectedData: UIApplication.shared.isProtectedDataAvailable) }
        }
        .onChange(of: phase, initial: true) { _, value in
            windows.changePhase(id, to: value, protectedData: UIApplication.shared.isProtectedDataAvailable)
            if value == .active { windows.startIfReady() }
        }
    }
}

private struct LockScreen: View {
    let windows: LibraryWindows
    let id: UUID
    private var lock: PrivacyLock { windows.lock }
    private var concealed: Bool { lock.concealed || windows.phases[id] != .active }
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var systemScheme

    private var scheme: ColorScheme {
        guard let theme = LibraryRoot.sharedThemes.current else { return systemScheme }
        return theme.isDaylight ? .light : .dark
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            switch lock.status {
            case .locked:
                if windows.gate != id {
                    LaunchSurface()
                    Button(lock.writingKey == nil || lock.review != nil ? "前往解锁窗口" : "前往书写窗口") {
                        windows.bringForward(windows.gate)
                    }
                    .buttonStyle(.glass)
                } else {
                    if let key = lock.writingKey {
                        LibraryRoot(windows: windows, windowID: id, writingKey: key)
                            .id(lock.lockCycle)
                            .environment(lock)
                            .environment(\.colorScheme, scheme)
                            // A standalone UIHostingController doesn't inherit the
                            // WindowGroup's phase. Its renderer must resume as well.
                            .environment(\.scenePhase, windows.phases[id] ?? .inactive)
                            .defaultAppStorage(DiaryApp.preferences)
                            .environment(\.locale, Locale(identifier: "zh-Hans"))
                            .accessibilityHidden(lock.review != nil || concealed)
                            .allowsHitTesting(lock.review == nil && !concealed)
                            .background(CurtainHost(windows: windows, id: id, covered: concealed, interactive: false, shieldOnly: true))
                    }
                    if lock.writingKey == nil || lock.review != nil {
                        CredentialPanel(initial: .unlock, notice: lock.unlockNotice ??
                            (lock.writingKey == nil ? "首次验证后，就能在锁定时写下新内容。" : nil),
                            retryIn: lock.waitSeconds)
                            .id(lock.revision)
                            .environment(lock)
                            .environment(\.colorScheme, scheme)
                            .transition(.opacity)
                            .zIndex(1)
                    }
                }
            case .unavailable:
                VStack(spacing: 24) {
                    Image(systemName: "lock")
                    Text("请解锁设备后重试").font(.footnote)
                    Button("重试") { Task { await lock.start() } }
                        .buttonStyle(.glass)
                        .disabled(lock.busy)
                }
            case .starting: LaunchSurface().zIndex(1).transition(.opacity)
            case .open: EmptyView()
            }
            if concealed && lock.status != .starting {
                LaunchSurface().environment(\.colorScheme, scheme).zIndex(2).transition(.identity)
            }
        }
        // Dissolve only the public launch art into the first locked form.
        // Covering an existing diary must always be immediate.
        .animation(!reduced && !lock.mounted && lock.status == .locked && !concealed
                   ? .easeInOut(duration: 0.2) : nil, value: lock.status == .starting)
        .animation(reduced ? nil : .easeInOut(duration: 0.2), value: lock.review != nil)
        .accessibilityHidden(concealed)
        .tint(Color(uiColor: .diaryAccent))
    }
}

// A separate scene window also obscures sheets, pickers and presented editors.
// The original view tree stays alive during authentication.
private struct CurtainHost: UIViewRepresentable {
    let windows: LibraryWindows
    let id: UUID
    let covered: Bool
    let interactive: Bool
    var shieldOnly = false

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) {
        view.shieldOnly = shieldOnly
        if !shieldOnly {
            view.bind = { windows.bind(id, to: $0) }
            if let scene = view.window?.windowScene { windows.bind(id, to: scene) }
        }
        view.apply = covered ? (windows, id, interactive) : nil
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) {
        view.apply = nil
    }

    final class Anchor: UIView {
        var shieldOnly = false
        private var curtain: UIWindow?
        private weak var source: UIWindow?
        private weak var focus: UIView?
        private var hidSource = false
        var bind: ((UIWindowScene) -> Void)?
        var apply: (LibraryWindows, UUID, Bool)? { didSet { update() } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // A full-screen presentation can temporarily detach the source view.
            if let window {
                source = window
                if let scene = window.windowScene { bind?(scene) }
            }
            update()
        }

        private func currentResponder(in view: UIView) -> UIView? {
            if view.isFirstResponder { return view }
            for child in view.subviews {
                if let active = currentResponder(in: child) { return active }
            }
            return nil
        }

        private func update() {
            guard let (windows, id, interactive) = apply, let scene = source?.windowScene else {
                let restore = curtain?.isKeyWindow == true
                if hidSource {
                    source?.accessibilityElementsHidden = false
                    hidSource = false
                }
                curtain?.isHidden = true
                curtain?.rootViewController = nil
                curtain = nil
                if restore, let source {
                    source.makeKey()
                    if focus?.window === source { focus?.becomeFirstResponder() }
                }
                focus = nil
                return
            }
            if curtain == nil {
                if let source, !source.accessibilityElementsHidden {
                    source.accessibilityElementsHidden = true
                    hidSource = true
                }
                let overlay = UIWindow(windowScene: scene)
                overlay.backgroundColor = .systemBackground
                overlay.accessibilityViewIsModal = true
                overlay.windowLevel = .normal + (shieldOnly ? 2 : 1)
                if shieldOnly {
                    overlay.overrideUserInterfaceStyle = source?.overrideUserInterfaceStyle ?? .unspecified
                    overlay.rootViewController = UIHostingController(rootView: LaunchSurface())
                } else {
                    let screen = LockScreen(windows: windows, id: id).scrollIndicators(.never)
                    overlay.rootViewController = UIHostingController(rootView: screen)
                }
                overlay.isHidden = false
                curtain = overlay
            }
            if interactive, curtain?.isKeyWindow != true {
                if let source {
                    focus = currentResponder(in: source)
                    source.endEditing(true)
                }
                curtain?.makeKeyAndVisible()
            }
        }
    }
}
