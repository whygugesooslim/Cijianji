import DiaryDomain
import SwiftUI

/// Keep the same native text view, undo stack and marked range across resizes.
final class DesktopTextView: NSTextView, @preconcurrency NSTextStorageDelegate {
    weak var book: DesktopBook?
    var passage = UUID()
    var source = DiaryBlock()
    var bodySize: CGFloat = 0
    var face: JournalFace?
    var replacing = false
    var pageActive = true
    private var restingSelection: NSRange?
    private var returningToLine = false
    var placeholder: String? {
        didSet { if oldValue != placeholder { needsDisplay = true } }
    }
    var visiblePlaceholder: String? {
        guard let placeholder, textStorage?.length == 0 else { return nil }
        return placeholder
    }
    var pendingHit: Int?
    var insertion: InsertionPoint? {
        guard isEditable, source.kind == .text else { return nil }
        return InsertionPoint(passageID: passage, blockID: source.id, offset: NSMaxRange(restingSelection ?? selectedRange()))
    }

    var ink: JournalTypography {
        let selection = selectedRange()
        if selection.length > 0, let storage = textStorage, selection.location < storage.length {
            return JournalTypography(storage.attributes(at: selection.location, effectiveRange: nil))
        }
        return JournalTypography(typingAttributes)
    }

    // A single text block can run for many screens. Anchor the line in the
    // old layout, then scroll only that page after AppKit applies its new size.
    func keepReadingLine(_ layout: NSLayoutManager, in container: NSTextContainer) {
        guard !returningToLine, let scroll = enclosingScrollView, !isEditable,
              visibleRect.minY > 1, visibleRect.height > 64, !string.isEmpty else { return }
        let point = CGPoint(x: bounds.midX, y: visibleRect.minY + 64)
        let index = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        guard index < layout.textStorage?.length ?? 0 else { return }
        let clip = scroll.contentView
        let block = source.id
        let y = line(index, in: layout, relativeTo: clip)
        returningToLine = true
        Task { [weak self, weak scroll] in
            guard let self else { return }
            defer { returningToLine = false }
            guard let scroll, enclosingScrollView === scroll, source.id == block,
                  !isEditable, let layout = layoutManager, index < layout.textStorage?.length ?? 0 else { return }
            let clip = scroll.contentView
            let delta = line(index, in: layout, relativeTo: clip) - y
            guard abs(delta) > 0.5 else { return }
            let target = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: delta))
            clip.scroll(to: target.origin)
            scroll.reflectScrolledClipView(clip)
        }
    }

    private func line(_ index: Int, in layout: NSLayoutManager, relativeTo clip: NSClipView) -> CGFloat {
        let glyph = layout.glyphIndexForCharacter(at: index)
        let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return convert(rect, to: clip).midY - clip.bounds.minY
    }

    override func layout() {
        super.layout()
        guard let index = pendingHit, bounds.height > 0, window != nil else { return }
        pendingHit = nil
        // Run once, after the outer scroll view has placed the other blocks.
        // A resize or manual scroll should not pull the reader back to the hit.
        Task { @MainActor [weak self] in
            guard let self, pageActive, !isEditable, let scroll = enclosingScrollView,
                  let layout = layoutManager, index < textStorage?.length ?? 0 else { return }
            let clip = scroll.contentView
            let y = line(index, in: layout, relativeTo: clip)
            let height = clip.bounds.height
            guard height > 0, y > height * 0.62 || y < 0 else { return }
            let target = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: y - height * 0.34))
            clip.scroll(to: target.origin)
            scroll.reflectScrolledClipView(clip)
        }
    }

    // Overriding drawInsertionPoint would switch AppKit to its older drawing path.
    // Keep the system indicator, its blink cycle and input-method geometry.
    private(set) weak var caret: NSTextInsertionIndicator?

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if let indicator = subview as? NSTextInsertionIndicator { caret = indicator }
    }

    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        super.updateInsertionPointStateAndRestartTimer(restartFlag)
        guard let caret, caret.superview === self, caret.displayMode != .hidden,
              let storage = textStorage, let font = typingAttributes[.font] as? NSFont ?? self.font else { return }
        let range = selectedRange(), native = caret.frame
        let height = font.pointSize + 2
        // AppKit can notify us again before supplying a fresh line rectangle.
        guard range.length == 0, range.location <= storage.length, native.height > height else { return }

        var frame = native
        let index = range.location, adjacent = max(0, index - 1)
        var center = native.maxY - (font.ascender - font.descender) / 2
        // Use only a laid-out glyph on the same line. After a wrap, the preceding
        // glyph may belong to a different line; use font metrics as for an empty line.
        if adjacent < storage.length, let layout = layoutManager, adjacent < layout.firstUnlaidCharacterIndex() {
            let glyph = layout.glyphIndexForCharacter(at: adjacent)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let top = textContainerOrigin.y + line.minY
            if top <= native.midY, native.midY < top + line.height {
                let baseline = top + layout.location(forGlyphAt: glyph).y
                center = baseline - inkCenter(at: adjacent, in: storage, font: font)
                frame.origin.x += caretShift(at: index, in: storage.mutableString, glyph: glyph, layout: layout, x: native.midX)
            }
        }
        frame.origin.y = min(native.maxY - height, max(native.minY, center - height / 2))
        frame.size.height = height
        caret.frame = frame
    }

    private func inkCenter(at index: Int, in storage: NSTextStorage, font: NSFont) -> CGFloat {
        let fallback = (font.ascender + font.descender) / 2
        guard let run = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont,
              abs(run.pointSize - font.pointSize) < 0.5 else { return fallback }
        var code = storage.mutableString.character(at: index)
        var glyph = CGGlyph()
        guard CTFontGetGlyphsForCharacters(run, &code, &glyph, 1) else { return fallback }
        let ink = CTFontGetBoundingRectsForGlyphs(run, .horizontal, &glyph, nil, 1)
        // Ignore punctuation, combining marks and unusually tall glyphs, as on iOS.
        guard ink.height >= font.pointSize * 0.55, ink.height <= font.pointSize * 1.1 else { return fallback }
        return ink.midY
    }

    private func caretShift(at index: Int, in text: NSString, glyph: Int, layout: NSLayoutManager, x: CGFloat) -> CGFloat {
        func blank(_ i: Int) -> Bool { UnicodeScalar(text.character(at: i))?.properties.isWhitespace == true }
        guard index > 0, !blank(index - 1) else { return 0 }
        // AppKit centers the two-point indicator on x. Leave half a point at the end.
        let halfWidth: CGFloat = 1
        let clearance = halfWidth + 0.5
        if index < text.length, !blank(index) {
            // Full-width stops leave room on the right. Keep other in-line positions unchanged.
            guard let stop = UnicodeScalar(text.character(at: index - 1)),
                  "，。、；：！？".unicodeScalars.contains(stop), x > bounds.minX + halfWidth else { return 0 }
            return -min(clearance / 2, x - bounds.minX - halfWidth)
        }
        var level: UInt8 = 0
        layout.getGlyphs(in: NSRange(location: glyph, length: 1), glyphs: nil, properties: nil,
                         characterIndexes: nil, bidiLevels: &level)
        let rtl = !level.isMultiple(of: 2)
        let room = rtl ? x - bounds.minX : bounds.maxX - x
        return (rtl ? -1 : 1) * min(clearance, max(0, room - halfWidth))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let visiblePlaceholder else { return }
        var attributes = typingAttributes
        attributes[.foregroundColor] = NSColor(WritingInk.moon).withAlphaComponent(0.44)
        (visiblePlaceholder as NSString).draw(with: NSRect(origin: textContainerOrigin, size: bounds.size),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
    }

    override var acceptsFirstResponder: Bool { pageActive && super.acceptsFirstResponder }

    override func becomeFirstResponder() -> Bool {
        guard pageActive, super.becomeFirstResponder() else { return false }
        if isEditable {
            book?.editor = self
            if let insertion { book?.anchor = insertion }
        }
        return true
    }

    private var canEditBody: Bool {
        isEditable && source.kind == .text && pageActive && book?.busy != true && !replacing && !hasMarkedText()
    }

    private var paragraphEdit: (NSTextStorage, NSRange, NSRange)? {
        guard canEditBody, let storage = textStorage, selectedRanges.count == 1 else { return nil }
        if let event = window?.currentEvent, event.type == .keyDown,
           !event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift, .function]) { return nil }
        let caret = selectedRange()
        guard caret.length == 0, caret.location <= storage.length else { return nil }
        return (storage, caret, storage.mutableString.paragraphRange(for: caret))
    }

    private func removingIndent(from attributes: JournalTypography.Attributes) -> NSParagraphStyle? {
        guard let style = attributes[.paragraphStyle] as? NSParagraphStyle, style.firstLineHeadIndent > 0,
              let copy = style.mutableCopy() as? NSMutableParagraphStyle else { return nil }
        copy.firstLineHeadIndent = 0
        return copy
    }

    override func deleteBackward(_ sender: Any?) {
        guard let (storage, caret, range) = paragraphEdit, caret.location == range.location else {
            super.deleteBackward(sender)
            return
        }
        var attributes = range.length == 0 ? typingAttributes : storage.attributes(at: range.location, effectiveRange: nil)
        guard let style = removingIndent(from: attributes) else {
            super.deleteBackward(sender)
            return
        }
        if range.length > 0, !shouldChangeText(in: range, replacementString: nil) { return }
        JournalTypography.removeIndent(in: storage, range: range, typing: &attributes, paragraph: style)
        if range.length == 0 {
            breakUndoCoalescing()
            setEmptyIndent(at: caret, from: typingAttributes, to: attributes)
        } else {
            setSelectedRange(caret)
            typingAttributes = attributes
            didChangeText()
        }
    }

    // No character owns the last empty paragraph's indent. Undo just the
    // typing style, without publishing a text edit or touching the previous line.
    private func setEmptyIndent(at caret: NSRange, from old: JournalTypography.Attributes,
                                to new: JournalTypography.Attributes) {
        guard canEditBody, let storage = textStorage, caret.location == storage.length,
              storage.mutableString.paragraphRange(for: caret).length == 0 else { return }
        if allowsUndo {
            undoManager?.registerUndo(withTarget: self) { $0.setEmptyIndent(at: caret, from: new, to: old) }
        }
        setSelectedRange(caret)
        typingAttributes = new
        if visiblePlaceholder != nil { needsDisplay = true }
        updateInsertionPointStateAndRestartTimer(true)
    }

    override func insertNewline(_ sender: Any?) {
        guard let (storage, caret, range) = paragraphEdit else {
            super.insertNewline(sender)
            return
        }
        let before = NSRange(location: range.location, length: caret.location - range.location)
        let prefix = storage.mutableString.substring(with: before).prefix { $0.isWhitespace }
        if prefix.isEmpty { super.insertNewline(sender) }
        else { super.insertText("\n" + prefix, replacementRange: caret) }
    }

    // Undo can restore a newline while leaving the previous paragraph's indent
    // on the text after it. Only repair the layout of that restored paragraph.
    func textStorage(_ storage: NSTextStorage, didProcessEditing actions: NSTextStorageEditActions,
                     range: NSRange, changeInLength delta: Int) {
        guard delta > 0, actions.contains(.editedCharacters) else { return }
        let start = NSMaxRange(range)
        guard start > 0, start < storage.length, storage.mutableString.character(at: start - 1) == 10,
              undoManager?.isUndoing == true, canEditBody else { return }
        let attributes = storage.attributes(at: start, effectiveRange: nil)
        guard !JournalTypography(attributes).indented, let style = removingIndent(from: attributes) else { return }
        let paragraph = storage.mutableString.paragraphRange(for: NSRange(location: start, length: 0))
        storage.addAttribute(.paragraphStyle, value: style, range: paragraph)
    }

    override func paste(_ sender: Any?) {
        // A paste cannot create unowned NSTextAttachments or bring in a foreign
        // HTML document. File drops use the same original-preserving importer.
        pasteAsPlainText(sender)
    }

    override func didChangeText() {
        super.didChangeText()
        invalidateIntrinsicContentSize()
        publishChange()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        // On cancellation didChangeText runs before AppKit clears the marked range.
        publishChange(afterComposition: true)
    }

    override func unmarkText() {
        guard hasMarkedText(), !replacing else { super.unmarkText(); return }
        // AppKit can clear the marked range and reinsert the result in one operation.
        replacing = true
        super.unmarkText()
        replacing = false
        publishChange(afterComposition: true)
    }

    func commitComposition() {
        if hasMarkedText() { unmarkText() }
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard pageActive, book?.busy != true else { return false }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    private func publishChange(afterComposition: Bool = false) {
        guard !replacing, isEditable, !hasMarkedText(), let storage = textStorage, let book else { return }
        var next = source
        next.text = storage.string
        if afterComposition, next.text.utf16.elementsEqual(source.text.utf16) { return }
        next.legacyRTF = nil
        next.styles = next.kind == .text ? JournalTypography.styles(storage) : nil
        guard next != source else { return }
        let previous = source
        source = next
        book.edit(passage) { $0.replaceText(next, replacing: previous, at: .now) }
        book.typing = true
        if let insertion { book.anchor = insertion }
    }

    var selectionForLock: NSRange? {
        guard isEditable, let window else { return nil }
        return window.firstResponder === self ? selectedRange() : restingSelection
    }

    func changePageFocus() {
        guard let window else { return }
        if !pageActive, window.firstResponder === self {
            commitComposition()
            if isEditable { restingSelection = selectedRange() }
            window.makeFirstResponder(nil)
        } else if pageActive, let selection = restingSelection {
            restingSelection = nil
            guard isEditable, let book, book.editor === self, book.sheet == nil,
                  NSMaxRange(selection) <= (string as NSString).length,
                  window.makeFirstResponder(self) else { return }
            setSelectedRange(selection)
        }
    }

    func apply(_ action: InkAction) {
        guard isEditable, source.kind == .text, !hasMarkedText(), let storage = textStorage else { return }
        let range = selectedRange()
        guard NSMaxRange(range) <= storage.length else { return }
        let target = range.length == 0 ? (string as NSString).paragraphRange(for: range) : range
        guard shouldChangeText(in: target, replacementString: nil) else { return }
        let style = JournalTypography.format(action, in: storage, selection: range, style: ink)
        setSelectedRange(range)
        typingAttributes = style.writingAttributes()
        didChangeText()
        window?.makeFirstResponder(self)
    }

    func requestFocus() {
        guard isEditable, let window, let book, book.focusBlock == source.id,
              pageActive, !book.busy, book.sheet == nil, !book.choosingPhoto else { return }
        if book.desk == nil, book.library?.lock.covered == true { return }
        if window.firstResponder !== self || book.focusRange != nil {
            // A rebuilt, inactive editor can restore its selection without taking focus.
            let restoreOnly = book.focusRange != nil && book.editor == nil &&
                (!window.isKeyWindow || window.attachedSheet != nil)
            guard restoreOnly || window.makeFirstResponder(self) else { return }
            let length = (string as NSString).length
            let range = book.focusRange ?? NSRange(location: length, length: 0)
            let start = min(length, range.location)
            setSelectedRange(NSRange(location: start, length: min(length - start, range.length)))
            if let insertion { book.anchor = insertion }
        }
        book.focusBlock = nil
        scrollRangeToVisible(selectedRange())
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { Task { [weak self] in self?.requestFocus() } }
    }
}

struct DesktopInk: NSViewRepresentable {
    let book: DesktopBook
    let passage: UUID
    let block: DiaryBlock
    let editing: Bool
    var active = true
    var preview: DesktopSearchPreview?
    var placeholder: String?
    var bodySize: CGFloat = InkParagraph.body.size
    @AppStorage(JournalFace.preference) private var face = JournalFace.defaultFace.rawValue

    func makeNSView(context: Context) -> DesktopTextView {
        let view = DesktopTextView(frame: .zero)
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isRichText = true
        view.textStorage?.delegate = view
        view.importsGraphics = false
        view.drawsBackground = false
        view.focusRingType = .none
        view.insertionPointColor = InkTone.gold.color
        view.selectedTextAttributes = [.backgroundColor: InkTone.gold.color.withAlphaComponent(0.17)]
        view.allowsUndo = true
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isHorizontallyResizable = false
        // SwiftUI owns the frame. A tracking container would measure the old
        // width while changing from one page to two and clip the last lines.
        view.isVerticallyResizable = false
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setAccessibilityLabel(block.supportsCaption ? "图注" : "正文")
        view.setAccessibilityIdentifier(block.supportsCaption ? "journal.caption" : "journal.text")
        return view
    }

    func updateNSView(_ view: DesktopTextView, context: Context) {
        view.book = book
        view.passage = passage
        view.placeholder = placeholder
        if view.pageActive != active {
            view.pageActive = active
            Task { [weak view] in view?.changePageFocus() }
        }
        let wasEditing = view.isEditable
        view.isEditable = editing
        view.isSelectable = true
        let selected = JournalFace(rawValue: face) ?? .defaultFace
        if !view.hasMarkedText(),
           view.source != block || wasEditing != editing || view.face != selected || view.bodySize != bodySize {
            view.replacing = true
            let prior = view.selectedRange()
            let same = view.source.id == block.id
            view.source = block
            view.face = selected
            view.bodySize = bodySize
            let rich = preview?.render(block) ??
                JournalTypography.page(block, bodySize: bodySize, editing: editing)
            view.textStorage?.setAttributedString(rich)
            if !same, preview?.firstBlock == block.id { view.pendingHit = preview?.marks[block.id]?.first?.location }
            if editing {
                let location = min(rich.length, same ? prior.location : rich.length)
                view.setSelectedRange(NSRange(location: location, length: same ? min(prior.length, rich.length-location) : 0))
                if rich.length == 0 {
                    view.typingAttributes = block.supportsCaption ? JournalTypography.captionAttributes(bodySize: bodySize)
                        : JournalTypography().writingAttributes()
                }
            }
            view.replacing = false
            view.invalidateIntrinsicContentSize()
        }
        if editing, book.focusBlock == block.id, !book.busy, book.sheet == nil, !book.choosingPhoto {
            Task { [weak view] in view?.requestFocus() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DesktopTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0,
              let layout = nsView.layoutManager, let container = nsView.textContainer else { return nil }
        if abs(container.size.width - width) > 0.2 {
            nsView.keepReadingLine(layout, in: container)
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
        layout.ensureLayout(for: container)
        let height = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        let minimum = bodySize * JournalTypography.pageScale * (block.supportsCaption ? 1.2 : 1.78)
        return CGSize(width: width, height: ceil(max(minimum, height)) + 2)
    }
}
