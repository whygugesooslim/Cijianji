import SwiftUI

@MainActor
final class DesktopLifecycle: NSObject, NSApplicationDelegate {
    weak var library: DesktopLibrary?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(sleeping), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(waking), name: name, object: nil)
        }
    }

    @objc private func sleeping() { library?.deactivate(protected: false) }
    @objc private func waking() { if NSApp.isActive { library?.activate() } }
    func applicationWillResignActive(_ notification: Notification) { library?.deactivate() }
    func applicationDidBecomeActive(_ notification: Notification) { library?.activate() }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let library else { return .terminateNow }
        guard !library.lock.busy else { return .terminateCancel }
        guard let writer = library.writer else { return .terminateNow }
        Task {
            let saved = await writer.saveForClose()
            if !saved { writer.window?.makeKeyAndOrderFront(nil) }
            sender.reply(toApplicationShouldTerminate: saved)
        }
        return .terminateLater
    }
}

/// The red button, the Window menu and ⌘W must all cross the same commit
/// boundary. Forward the rest of the window lifecycle to SwiftUI.
struct DesktopHost: NSViewRepresentable {
    let book: DesktopBook
    func makeNSView(context: Context) -> Host { Host(book) }
    func updateNSView(_ view: Host, context: Context) {}

    final class Host: NSView, NSWindowDelegate {
        private weak var book: DesktopBook?
        private nonisolated(unsafe) weak var original: NSWindowDelegate?
        private var closing = false

        init(_ book: DesktopBook) {
            self.book = book
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let book else { return }
            book.window = window
            window.isRestorable = false
            window.title = DiaryApp.displayName
            if window.delegate !== self {
                original = window.delegate
                window.delegate = self
            }
        }

        nonisolated override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }

        nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
            original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard let book else { return true }
            guard !closing, !book.busy, book.library?.lock.busy != true else { return false }
            guard book.editing || book.desk != nil else { return original?.windowShouldClose?(sender) ?? true }
            closing = true
            Task {
                let saved = await book.saveForClose()
                closing = false
                if saved { sender.performClose(nil) }
                else { sender.makeKeyAndOrderFront(nil) }
            }
            return false
        }
    }
}
