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
        // Join the active operation before its result can disappear. Reply
        // only after AppKit has received terminateLater.
        let saving = Task.immediate { await writer.saveForClose() }
        Task {
            let saved = await saving.value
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
            guard !closing, book.canClose, book.library?.lock.busy != true else { return false }
            guard book.editing || book.desk != nil else { return original?.windowShouldClose?(sender) ?? true }
            closing = true
            let saving = Task.immediate { await book.saveForClose() }
            Task {
                let saved = await saving.value
                closing = false
                if saved { sender.performClose(nil) }
                else { sender.makeKeyAndOrderFront(nil) }
            }
            return false
        }
    }
}

struct DesktopWindowFrame: ViewModifier {
    let book: DesktopBook

    func body(content: Content) -> some View {
        // A full-window native view can hide the page from accessibility hit tests,
        // even when its ordinary hitTest returns nil.
        content
            .background { DesktopHost(book: book).frame(width: 0, height: 0) }
            .overlay { edges.ignoresSafeArea() }
    }

    private var edges: some View {
        GeometryReader { geometry in
            let x = geometry.size.width, y = geometry.size.height
            let corner: CGFloat = 16, rim: CGFloat = 7
            let regions: [(NSCursor.FrameResizePosition, CGRect)] = [
                (.topLeft, CGRect(x: 0, y: 0, width: corner, height: corner)),
                (.topRight, CGRect(x: x-corner, y: 0, width: corner, height: corner)),
                (.bottomLeft, CGRect(x: 0, y: y-corner, width: corner, height: corner)),
                (.bottomRight, CGRect(x: x-corner, y: y-corner, width: corner, height: corner)),
                (.top, CGRect(x: corner, y: 0, width: x-2*corner, height: rim)),
                (.bottom, CGRect(x: corner, y: y-rim, width: x-2*corner, height: rim)),
                (.left, CGRect(x: 0, y: corner, width: rim, height: y-2*corner)),
                (.right, CGRect(x: x-rim, y: corner, width: rim, height: y-2*corner))
            ]
            ForEach(regions.indices, id: \.self) { index in
                let (edge, frame) = regions[index]
                Region(edge: edge)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
            }
        }
    }

    private struct Region: NSViewRepresentable {
        let edge: NSCursor.FrameResizePosition
        func makeNSView(context: Context) -> Handle { Handle(edge) }
        func updateNSView(_ view: Handle, context: Context) {}
    }

    final class Handle: NSView {
        private let edge: NSCursor.FrameResizePosition
        private var resize: (start: NSPoint, frame: NSRect)?

        init(_ edge: NSCursor.FrameResizePosition) {
            self.edge = edge
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        private var canResize: Bool {
            guard let window, window.styleMask.contains(.resizable) else { return false }
            return !window.styleMask.contains(.fullScreen) && window.attachedSheet == nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            canResize ? super.hitTest(point) : nil
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            if canResize { addCursorRect(bounds, cursor: .frameResize(position: edge, directions: .all)) }
        }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window, canResize else { return }
            resize = (window.convertPoint(toScreen: event.locationInWindow), window.frame)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let resize, canResize else { return }
            let p = window.convertPoint(toScreen: event.locationInWindow)
            let initial = resize.frame, minSize = window.minSize, maxSize = window.maxSize
            let dx = p.x - resize.start.x, dy = p.y - resize.start.y
            var frame = initial
            if [.left, .topLeft, .bottomLeft].contains(edge) {
                frame.size.width = min(maxSize.width, max(minSize.width, initial.width - dx))
                frame.origin.x = initial.maxX - frame.width
            } else if [.right, .topRight, .bottomRight].contains(edge) {
                frame.size.width = min(maxSize.width, max(minSize.width, initial.width + dx))
            }
            if [.bottom, .bottomLeft, .bottomRight].contains(edge) {
                frame.size.height = min(maxSize.height, max(minSize.height, initial.height - dy))
                frame.origin.y = initial.maxY - frame.height
            } else if [.top, .topLeft, .topRight].contains(edge) {
                let top = window.screen?.visibleFrame.maxY ?? CGFloat.greatestFiniteMagnitude
                frame.size.height = min(maxSize.height, top - initial.minY, max(minSize.height, initial.height + dy))
            }
            if frame != window.frame { window.setFrame(frame, display: true) }
        }

        override func mouseUp(with event: NSEvent) { resize = nil }
    }
}
