import DiaryDomain
import SwiftUI

extension EnvironmentValues {
    @Entry var paperHidden = false
}

struct PagePin: View {
    var pinned: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 16, weight: .light))
                .rotationEffect(.degrees(pinned ? 0 : 28))
                .foregroundStyle(WritingInk.gold)
        }
        .buttonStyle(JournalButtonStyle(resting: pinned ? 0.83 : 0.48, disc: false))
        .accessibilityLabel(pinned ? "收回参照" : "留作参照")
        .accessibilityIdentifier(pinned ? "reference.release" : "reader.pin")
    }
}

struct ReferenceDate: View {
    let day: Day
    var inSky = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: inSky ? "pin.fill" : "book.pages").font(.system(size: 13, weight: .light))
                Text(verbatim: day.description.replacingOccurrences(of: "-", with: " · "))
                    .font(.custom("Georgia", size: 13))
            }
            .foregroundStyle(WritingInk.gold)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .modifier(WritingGlass(shape: Capsule()))
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(inSky ? "收回参照 \(day.description)" : "换看 \(day.description)")
        .accessibilityIdentifier(inSky ? "reference.release" : "reference.flip")
    }
}

private struct PaperVisibility: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        content
            .environment(\.paperHidden, hidden)
            .opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            .accessibilityElement(children: hidden ? .ignore : .contain)
            .accessibilityHidden(true, isEnabled: hidden)
    }
}

// A transparent stack can still expose its SwiftUI buttons to VoiceOver.
// Only the paper itself must stay mounted to retain the cursor and scroll.
struct PaperControls: ViewModifier {
    @Environment(\.paperHidden) private var hidden

    func body(content: Content) -> some View {
        if hidden { content.hidden() }
        else { content }
    }
}

extension PaperMeasure {
    static func switchInset(in size: CGSize, paired: Bool) -> CGFloat {
        paired && size.width < 610 ? 48 : 0
    }
}

// Keep each scroll view and the text input mounted across rotation, split
// view and the compact date switch. Only the visible sheet accepts input.
struct PadSpread<Primary: View, Reference: View>: View {
    let size: CGSize
    let day: Day
    let other: Day?
    @Binding var turned: Bool
    @ViewBuilder let primary: (CGFloat) -> Primary
    @ViewBuilder let reference: (CGFloat) -> Reference
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let width = PaperMeasure.viewport(size, paired: other != nil).width
        let split = width < size.width
        let readingLeft = other != nil && !split && turned
        let inset = PaperMeasure.switchInset(in: size, paired: other != nil)
        let height = max(0, size.height - inset)
        ZStack {
            primary(width)
                .frame(width: width, height: height)
                .clipped()
                .modifier(PaperVisibility(hidden: readingLeft))
                .frame(width: size.width, height: size.height, alignment: .bottomTrailing)
            if let other {
                let visible = split || readingLeft
                reference(width)
                    .frame(width: width, height: height)
                    .clipped()
                    .modifier(PaperVisibility(hidden: !visible))
                    .frame(width: size.width, height: size.height, alignment: .bottomLeading)
                    .id(other)
                if split {
                    LinearGradient(colors: [.clear, WritingInk.gold.opacity(0.05), .white.opacity(0.06), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 44)
                        .mask(LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .top, endPoint: .bottom))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .top) {
            if let other, !split {
                ReferenceDate(day: readingLeft ? day : other) {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { turned.toggle() }
                }
                .padding(.top, inset == 0 ? 9 : 1)
            }
        }
        .onChange(of: split) { if split { turned = false } }
        .onChange(of: day) { turned = false }
        .onChange(of: other) { turned = false }
    }
}

// Resolve the line only when scrolling stops. Keeping the actual text view
// and UTF-16 offset works even for a page consisting of one long paragraph.
@MainActor final class PaperPosition {
    private weak var ink: InkTextView?
    private var index = 0
    private var distance: CGFloat = 0
    private var fraction: CGFloat = 0

    func remember(_ scroll: UIScrollView) {
        ink = nil
        let top = scroll.contentOffset.y
        let span = max(1, scroll.contentSize.height - scroll.bounds.height)
        fraction = min(1, max(0, top / span))
        guard top > 1, top < span - 1 else { return }
        let point = CGPoint(x: scroll.bounds.midX, y: top + min(64, scroll.bounds.height * 0.25))
        var target = scroll.hitTest(point, with: nil)
        while let view = target, view !== scroll {
            if let text = view as? InkTextView,
               let position = text.closestPosition(to: scroll.convert(point, to: text)) {
                index = text.offset(from: text.beginningOfDocument, to: position)
                distance = text.convert(text.caretRect(for: position), to: scroll).midY - top
                ink = text
                return
            }
            target = view.superview
        }
    }

    func restore(_ scroll: UIScrollView) {
        guard !scroll.isTracking, !scroll.isDecelerating else { return }
        let span = max(0, scroll.contentSize.height - scroll.bounds.height)
        var top = span * fraction
        if let ink, ink.isDescendant(of: scroll), let position = ink.position(from: ink.beginningOfDocument, offset: index) {
            top = ink.convert(ink.caretRect(for: position), to: scroll).midY - distance
        }
        let y = min(span, max(0, top))
        if abs(y - scroll.contentOffset.y) > 0.5 {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
        }
    }
}

extension FocusedValues {
    @Entry var padActions: PadCommands.Actions?
}

// The focused scene supplies the target, even when two scenes are active.
// No bare keys enter the command table while a text field is being edited.
struct PadCommands: Commands {
    struct Actions {
        let book: Notebook
        let write: () -> Void
        let search: () -> Void
        let history: () -> Void
    }

    @FocusedValue(\.padActions) private var actions

    var body: some Commands {
        CommandGroup(after: .newItem) {
            if let actions {
                let book = actions.book
                if book.writing {
                    Button("完成书写") { book.perform { try await book.finish() } }
                        .keyboardShortcut(.return)
                } else {
                    Button("写日记", action: actions.write).keyboardShortcut("n")
                    if UIApplication.shared.supportsMultipleScenes {
                        Button("新建窗口") { UIApplication.shared.activateSceneSession(for: .init()) }
                            .keyboardShortcut("n", modifiers: [.command, .shift])
                    }
                    Button("检索", action: actions.search).keyboardShortcut("f")
                    if let day = book.page?.day {
                        if book.store.writing == nil {
                            Button("留作参照", action: book.keepReference)
                                .keyboardShortcut("p", modifiers: [.command, .shift])
                            if let older = book.neighbor(of: day, older: true) {
                                Button("读更早一篇") { book.requestRead(older, revisit: book.revisit) }
                                    .keyboardShortcut(.leftArrow, modifiers: [])
                            }
                            if let newer = book.neighbor(of: day, older: false) {
                                Button("读更近一篇") { book.requestRead(newer, revisit: book.revisit) }
                                    .keyboardShortcut(.rightArrow, modifiers: [])
                            }
                        }
                        Button("返回", action: book.requestClose).keyboardShortcut(.escape, modifiers: [])
                    } else {
                        Button("时间总览", action: actions.history).keyboardShortcut("y")
                        if book.reference != nil {
                            Button("收回参照", action: book.dropReference).keyboardShortcut(.escape, modifiers: [])
                        }
                    }
                }
            }
        }
    }
}
