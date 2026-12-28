import DiaryDomain
import SwiftUI

/// The toolbar may replace the keyboard without losing the user's selection.
@Observable @MainActor
final class InkCursor {
    var passageID: UUID?
    var blockID: UUID?
    var keyboardOpen = false
    var wantsFocus: UUID?
    var keyboardRequested: Bool { keyboardOpen || wantsFocus != nil }
    var startAtLeadingEdge = false
    var style = JournalTypography()
    @ObservationIgnored weak var editor: InkCoordinator?

    func insertion(in parts: [Passage]) -> InsertionPoint? {
        let selected = parts.first { $0.id == passageID }
        if let selected, let blockID, selected.blocks.contains(where: { $0.id == blockID && $0.kind == .text }) {
            let range = editor?.owner.block.id == blockID ? editor?.selection : nil
            return InsertionPoint(passageID: selected.id, blockID: blockID,
                                  offset: range.map(NSMaxRange) ?? Int.max)
        }
        // Grouping adjacent photos may consume the empty text field under
        // the caret. Prefer this passage, then the editor's trailing blank.
        if let selected, let text = selected.blocks.last(where: { $0.kind == .text }) {
            return InsertionPoint(passageID: selected.id, blockID: text.id, offset: Int.max)
        }
        guard let last = parts.last, let text = last.blocks.last(where: { $0.kind == .text }) else { return nil }
        return InsertionPoint(passageID: last.id, blockID: text.id, offset: Int.max)
    }

    func dismiss() {
        wantsFocus = nil
        editor?.view?.resignFirstResponder()
    }

    func focus(passage: UUID, block: UUID, fromStart: Bool = false) {
        passageID = passage
        blockID = block
        startAtLeadingEdge = fromStart
        wantsFocus = block
    }

    func reset() {
        dismiss()
        editor = nil
        passageID = nil
        blockID = nil
        keyboardOpen = false
        style = JournalTypography()
    }
}

@MainActor
final class InkCoordinator: NSObject, UITextViewDelegate, @preconcurrency NSTextStorageDelegate {
    var owner: InkEditor
    weak var view: UITextView?
    private var rich = false
    private var changing = false
    private var pendingFocus: CADisplayLink?
    private weak var pendingCaret: UITextView?
    private(set) var selection = NSRange(location: 0, length: 0)

    init(_ owner: InkEditor) { self.owner = owner }

    func textStorage(_ storage: NSTextStorage, willProcessEditing actions: NSTextStorage.EditActions,
                     range: NSRange, changeInLength delta: Int) {
        guard range.length > 0 else { return }
        // A paste, undo or the first letter of a styled empty paragraph can
        // reintroduce formatting after the last styled span was removed.
        if !changing, !rich, owner.editing, owner.block.kind == .text {
            rich = JournalTypography.needsStyles(in: storage, range: range)
        }
        JournalTypography.alignFigures(in: storage, range: range)
    }

    func update(_ next: InkEditor, view: UITextView) {
        let changed = owner.block != next.block
        let refresh = self.view == nil || changed || (SkyPlatform.largeScreen && owner.editing != next.editing) ||
            (owner.bodySize != next.bodySize && view.markedTextRange == nil)
        if self.view == nil { view.textStorage.delegate = self }
        self.view = view
        changing = true
        defer { changing = false }
        // An external edit (e.g. joining two text blocks) supersedes the
        // old text storage. Never pair that storage with the new owner.
        if changed, view.markedTextRange != nil { view.unmarkText() }
        owner = next

        if view.isEditable != next.editing {
            view.isEditable = next.editing
            view.isSelectable = true
        }
        let caption = next.block.supportsCaption
        view.accessibilityIdentifier = (next.editing ? "editor." : "reader.") + (caption ? "caption" : "text")
        view.accessibilityLabel = next.editing ? (caption ? "图注" : "日记正文") : nil
        if refresh {
            rich = !caption && next.block.hasFormatting
            view.returnKeyType = caption ? .done : .default
            view.attributedText = JournalTypography.page(next.block, bodySize: next.bodySize, editing: next.editing)
            let end = view.textStorage.length
            selection = NSRange(location: end, length: 0)
            if next.editing {
                view.selectedRange = selection
                if caption {
                    view.typingAttributes = JournalTypography.captionAttributes(bodySize: next.bodySize)
                } else {
                    view.typingAttributes = end == 0 ? JournalTypography().writingAttributes()
                        : view.textStorage.attributes(at: end - 1, effectiveRange: nil)
                }
            }
            view.invalidateIntrinsicContentSize()
        }
        focusWhenReady()
    }

    func focusWhenReady() {
        guard owner.editing, owner.requested, let view, view.window != nil else {
            pendingFocus?.invalidate()
            pendingFocus = nil
            return
        }
        guard pendingFocus == nil else { return }
        // Cold keyboard setup can block the main thread. Commit the page and
        // its entrance animation to Core Animation before requesting focus.
        let link = CADisplayLink(target: self, selector: #selector(focusOnRefresh(_:)))
        pendingFocus = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func focusOnRefresh(_ link: CADisplayLink) {
        link.invalidate()
        guard pendingFocus === link else { return }
        pendingFocus = nil
        guard let view, view.window != nil, view.isEditable, owner.editing,
              owner.cursor.wantsFocus == owner.block.id else { return }
        let leading = owner.cursor.startAtLeadingEdge
        let restore = leading ? NSRange(location: 0, length: 0) : selection
        let prior = leading && view.textStorage.length > 0
            ? view.textStorage.attributes(at: 0, effectiveRange: nil) : view.typingAttributes
        if view.becomeFirstResponder() {
            owner.cursor.wantsFocus = nil
            view.selectedRange = restore
            view.typingAttributes = prior
            owner.cursor.style = JournalTypography(prior)
            revealCaret()
        }
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        let cursor = owner.cursor
        cursor.editor = self
        cursor.passageID = owner.passageID
        cursor.blockID = owner.block.id
        cursor.wantsFocus = nil
        cursor.keyboardOpen = true
        textViewDidChangeSelection(textView)
    }

    func settleComposition() {
        guard !changing, let view, owner.editing, view.markedTextRange != nil else { return }
        changing = true
        defer { changing = false }
        view.unmarkText()
        selection = view.selectedRange
        commit(view)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if owner.cursor.editor === self { owner.cursor.keyboardOpen = false }
        if !changing, textView.text != owner.block.text { commit(textView) }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange,
                  replacementText text: String) -> Bool {
        if owner.block.supportsCaption, text == "\n", textView.markedTextRange == nil {
            textView.resignFirstResponder()
            return false
        }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !changing else { return }
        // Leave the marked range to the IME until the candidate is accepted.
        if textView.markedTextRange == nil { commit(textView) }
        textView.invalidateIntrinsicContentSize()
        revealCaret()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !changing, textView.isFirstResponder, textView.markedTextRange == nil,
              owner.cursor.editor === self else { return }
        selection = textView.selectedRange
        owner.cursor.style = JournalTypography(textView.typingAttributes)
        revealCaret()
    }

    // At a true paragraph start, the first delete removes the layout indent.
    // Keep every inline run intact and leave subsequent deletes to TextKit.
    func removeIndent(in view: UITextView) -> Bool {
        let caret = view.selectedRange
        guard !changing, view.isEditable, view.markedTextRange == nil,
              caret.length == 0, caret.location <= view.textStorage.length else { return false }
        let range = view.textStorage.mutableString.paragraphRange(for: caret)
        guard caret.location == range.location else { return false }
        var attrs = range.length == 0 ? view.typingAttributes
            : view.textStorage.attributes(at: range.location, effectiveRange: nil)
        guard let style = (attrs[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle,
              style.firstLineHeadIndent > 0 else { return false }
        changing = true
        defer { changing = false }
        style.firstLineHeadIndent = 0
        JournalTypography.removeIndent(in: view.textStorage, range: range, typing: &attrs, paragraph: style)
        view.selectedRange = caret
        view.typingAttributes = attrs
        owner.cursor.style = JournalTypography(attrs)
        rich = true
        commit(view)
        view.invalidateIntrinsicContentSize()
        revealCaret()
        return true
    }

    func apply(_ action: InkAction) {
        // On a wide iPad the palette and the IME can both be visible.
        // Commit the marked range before applying styles to the selection.
        if SkyPlatform.largeScreen { settleComposition() }
        guard owner.block.kind == .text, let view, view.isEditable, owner.cursor.editor === self,
              selection.location <= view.textStorage.length,
              selection.length <= view.textStorage.length - selection.location else { return }
        changing = true
        defer { changing = false }
        let style = JournalTypography.format(action, in: view.textStorage,
                                              selection: selection, style: owner.cursor.style)
        view.selectedRange = selection
        view.typingAttributes = style.writingAttributes()
        owner.cursor.style = style
        rich = true
        commit(view)
        switch action {
        case .tone, .strike, .underline: break
        case .bold, .italic, .scale, .paragraph: view.invalidateIntrinsicContentSize()
        }
    }

    private func commit(_ view: UITextView) {
        guard owner.editing else { return }
        var changed = owner.block
        changed.text = view.textStorage.string
        changed.styles = rich ? JournalTypography.styles(view.textStorage) : nil
        rich = changed.styles != nil
        changed.legacyRTF = nil
        guard changed != owner.block else { return }
        let previous = owner.block
        owner.block = changed
        owner.changed(previous, changed)
    }

    func revealCaret() {
        // Text and selection callbacks often arrive together. Read the final
        // selection once on the same main-actor turn used for scrolling.
        guard let view, pendingCaret !== view else { return }
        pendingCaret = view
        Task { @MainActor [weak self, weak view] in
            guard let self, let view, self.pendingCaret === view else { return }
            self.pendingCaret = nil
            guard self.view === view, view.isFirstResponder, let end = view.selectedTextRange?.end else { return }
            var ancestor = view.superview
            while let current = ancestor {
                if let scroll = current as? UIScrollView, scroll.isScrollEnabled {
                    guard !scroll.isTracking, !scroll.isDecelerating else { return }
                    let caret = view.convert(view.caretRect(for: end), to: scroll)
                    let beside = SkyPlatform.largeScreen && PaperMeasure.toolsFit(in: scroll.bounds.size)
                    scroll.scrollRectToVisible(caret.insetBy(dx: 0, dy: beside ? -34 : -22), animated: false)
                    return
                }
                ancestor = current.superview
            }
        }
    }
}

final class InkTextView: UITextView {
    // Measure adjacent ink above the baseline. A comma, a combining mark or a
    // very short stroke should not make the insertion point jump up and down.
    private func inkCenter(at index: Int, face: UIFont) -> CGFloat {
        let fallback = (face.ascender + face.descender) / 2
        let i = max(0, index - 1)
        guard i < textStorage.length,
              let run = textStorage.attribute(.font, at: i, effectiveRange: nil) as? UIFont,
              abs(run.pointSize - face.pointSize) < 0.5 else { return fallback }
        var code = textStorage.mutableString.character(at: i)
        var glyph = CGGlyph()
        guard CTFontGetGlyphsForCharacters(run, &code, &glyph, 1) else { return fallback }
        let bounds = CTFontGetBoundingRectsForGlyphs(run, .horizontal, &glyph, nil, 1)
        guard bounds.height >= face.pointSize * 0.55, bounds.height <= face.pointSize * 1.1 else {
            return fallback
        }
        return bounds.midY
    }

    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        guard !rect.isEmpty, rect.minY.isFinite,
              let face = typingAttributes[.font] as? UIFont ?? font else { return rect }
        let height = min(rect.height, face.pointSize + 2)
        let index = offset(from: beginningOfDocument, to: position)
        // The paragraph's extra leading is above the glyphs. Anchor to the
        // actual line baseline, including when a run has a different size.
        let inset = textContainerInset
        let point = CGPoint(x: max(0, rect.midX - inset.left), y: rect.midY - inset.top)
        var baseline = rect.maxY + face.descender
        if let fragment = textLayoutManager?.textLayoutFragment(for: point) {
            let top = fragment.layoutFragmentFrame.minY + inset.top
            if let line = fragment.textLineFragments.first(where: {
                let bounds = $0.typographicBounds
                return top + bounds.minY <= rect.midY && rect.midY < top + bounds.maxY
            }), line.glyphOrigin.y > 0 {
                baseline = top + line.typographicBounds.minY + line.glyphOrigin.y
            }
        }
        let center = baseline - inkCenter(at: index, face: face)
        rect.origin.y = min(rect.maxY - height, max(rect.minY, center - height / 2))
        rect.size.height = height
        // The native caret straddles the insertion point. Move its inner edge
        // just past the advance at a line end, without changing text layout.
        let source = textStorage.mutableString
        func blank(_ i: Int) -> Bool {
            guard let scalar = UnicodeScalar(source.character(at: i)) else { return false }
            return scalar.properties.isWhitespace
        }
        if index > 0, index <= source.length, !blank(index - 1) {
            if index == source.length || blank(index) {
                let rtl = baseWritingDirection(for: position, in: .backward) == .rightToLeft
                let room = rtl ? rect.minX - inset.left : bounds.width - inset.right - rect.maxX
                rect.origin.x += (rtl ? -1 : 1) * min(rect.width / 2 + 0.5, max(0, room))
            } else {
                rect = rect.insetBy(dx: max(0, (rect.width - 1.25) / 2), dy: 0)
                // Full-width Chinese stops leave space on their right.
                if let before = UnicodeScalar(source.character(at: index - 1)),
                   "，。、；：！？".unicodeScalars.contains(before), rect.minX > inset.left + 1 {
                    rect.origin.x -= 0.75
                }
            }
        }
        return rect
    }

    override func deleteBackward() {
        if (delegate as? InkCoordinator)?.removeIndent(in: self) == true { return }
        super.deleteBackward()
    }

    override func insertText(_ text: String) {
        // TextKit carries the paragraph style. Also carry any extra spaces
        // the writer typed, without changing pasted text or marked input.
        let caret = selectedRange
        guard text == "\n", returnKeyType != .done, markedTextRange == nil, caret.length == 0,
              caret.location <= textStorage.length else {
            super.insertText(text)
            return
        }
        let source = textStorage.mutableString
        let start = source.paragraphRange(for: caret).location
        let before = source.substring(with: NSRange(location: start, length: caret.location - start))
        super.insertText(text + before.prefix { $0.isWhitespace })
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        (delegate as? InkCoordinator)?.focusWhenReady()
    }
}

struct InkEditor: UIViewRepresentable {
    var block: DiaryBlock
    let passageID: UUID
    let editing: Bool
    let requested: Bool
    let cursor: InkCursor
    var bodySize = InkParagraph.body.size
    let changed: (_ previous: DiaryBlock, _ updated: DiaryBlock) -> Void

    func makeCoordinator() -> InkCoordinator { InkCoordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = InkTextView()
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.backgroundColor = .clear
        view.tintColor = InkTone.gold.color
        view.keyboardAppearance = .default
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if SkyPlatform.largeScreen {
            let keyboard: UIKeyboardAppearance = context.environment.colorScheme == .dark ? .dark : .light
            if view.keyboardAppearance != keyboard { view.keyboardAppearance = keyboard }
        }
        context.coordinator.update(self, view: view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(block.supportsCaption ? 22 : 32, ceil(measured.height)))
    }
}
