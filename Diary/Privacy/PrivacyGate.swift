import SwiftUI
import UIKit

// Keep exactly the system's launch artwork until the first complete app frame.
// No entry, date or account data is available on this surface.
struct LaunchSurface: View {
    private struct Background: UIViewControllerRepresentable {
        func makeUIViewController(context: Context) -> UIViewController {
            let controller = UIStoryboard(name: "Launch", bundle: nil).instantiateInitialViewController() ?? UIViewController()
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

struct PrivacyGate<Content: View>: View {
    @Environment(\.scenePhase) private var phase
    @State private var lock = PrivacyLock()
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            if lock.mounted {
                content()
                    .environment(lock)
                    .accessibilityHidden(lock.covered)
                    .allowsHitTesting(!lock.covered)
                    .background(CurtainHost(lock: lock, covered: lock.covered, interactive: lock.status == .locked))
            } else {
                LockScreen(lock: lock)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            lock.lockNow()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            lock.protectedDataReturned(active: phase == .active)
            startIfReady()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            lock.leave(protectedData: UIApplication.shared.isProtectedDataAvailable)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            lock.checkReturn(protectedData: UIApplication.shared.isProtectedDataAvailable)
        }
        .onChange(of: phase, initial: true) { _, value in
            switch value {
            case .inactive: lock.deactivate()
            case .background: lock.leave(protectedData: UIApplication.shared.isProtectedDataAvailable)
            case .active:
                lock.activate(protectedData: UIApplication.shared.isProtectedDataAvailable)
                startIfReady()
            @unknown default: lock.deactivate()
            }
        }
    }

    private func startIfReady() {
        guard phase == .active, lock.status == .starting || lock.status == .unavailable,
              UIApplication.shared.isProtectedDataAvailable else { return }
        Task {
            await Task.detached { TransferFile.removeAbandoned() }.value
            await lock.start()
        }
    }
}

private struct LockScreen: View {
    let lock: PrivacyLock
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            switch lock.status {
            case .locked:
                CredentialPanel(initial: .unlock, notice: lock.unlockNotice, retryIn: lock.waitSeconds)
                    .id(lock.revision)
                    .environment(lock)
                    .transition(.identity)
            case .unavailable:
                VStack(spacing: 24) {
                    Image(systemName: "lock")
                    Text("请解锁 iPhone 后重试").font(.footnote)
                    Button("重试") { Task { await lock.start() } }
                        .buttonStyle(.glass)
                        .disabled(lock.busy)
                }
            case .starting: LaunchSurface().zIndex(1).transition(.opacity)
            case .open: EmptyView()
            }
            if lock.concealed && lock.status != .starting {
                LaunchSurface().zIndex(2).transition(.identity)
            }
        }
        // Dissolve only the public launch art into the first locked form.
        // Covering an existing diary must always be immediate.
        .animation(!reduced && !lock.mounted && lock.status == .locked && !lock.concealed
                   ? .easeInOut(duration: 0.2) : nil, value: lock.status == .starting)
        .accessibilityHidden(lock.concealed)
        .tint(Color(uiColor: .diaryAccent))
    }
}

// A separate scene window also obscures sheets, pickers and presented editors.
// The original view tree stays alive during authentication.
private struct CurtainHost: UIViewRepresentable {
    let lock: PrivacyLock
    let covered: Bool
    let interactive: Bool

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) {
        view.apply = covered ? (lock, interactive) : nil
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) {
        view.apply = nil
    }

    final class Anchor: UIView {
        private var curtain: UIWindow?
        private weak var source: UIWindow?
        private weak var focus: UIView?
        var apply: (PrivacyLock, Bool)? { didSet { update() } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // A full-screen presentation can temporarily detach the source view.
            if let window { source = window }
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
            guard let (lock, interactive) = apply, let scene = source?.windowScene else {
                let restore = curtain?.isKeyWindow == true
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
                let overlay = UIWindow(windowScene: scene)
                overlay.backgroundColor = .systemBackground
                overlay.windowLevel = .normal + 1
                overlay.rootViewController = UIHostingController(rootView: LockScreen(lock: lock))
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
