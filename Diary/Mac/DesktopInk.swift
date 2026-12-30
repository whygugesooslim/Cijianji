import DiaryDomain
import SwiftUI

/// Keep the same native text view, undo stack and marked range across resizes.
final class DesktopTextView: NSTextView {
    weak var book: DesktopBook?
    var passage = UUID()
    var source = DiaryBlock()
    var bodySize: CGFloat = 0
    var face: JournalFace?
    var replacing = false
    var pageActive = true
    private var restingSelection: NSRange?
    private var returningToLine = false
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

    override var acceptsFirstResponder: Bool { pageActive && super.acceptsFirstResponder }

    override func becomeFirstResponder() -> Bool {
        guard pageActive, super.becomeFirstResponder() else { return false }
        if isEditable {
            book?.editor = self
            if let insertion { book?.anchor = insertion }
        }
        return true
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

    func commitComposition() {
        guard hasMarkedText() else { return }
        unmarkText()
        publishChange()
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard pageActive, book?.busy != true else { return false }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    private func publishChange() {
        guard !replacing, isEditable, !hasMarkedText(), let storage = textStorage, let book else { return }
        var next = source
        next.text = storage.string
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
    var bodySize: CGFloat = InkParagraph.body.size
    @AppStorage(JournalFace.preference) private var face = JournalFace.defaultFace.rawValue

    func makeNSView(context: Context) -> DesktopTextView {
        let view = DesktopTextView(frame: .zero)
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isRichText = true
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
