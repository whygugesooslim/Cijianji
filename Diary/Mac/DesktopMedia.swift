import AppKit
import DiaryDomain
import ImageIO
import SwiftUI

// PhotoImport supplies the shared image formats, orientation and row layout.
enum DiaryImages {}

enum DesktopMedia {
    // Include additions below the first screen, ignoring any since removed.
    @concurrent static func checkOriginals(_ entry: JournalEntry, ids: Set<UUID>, in media: MediaVault) async throws {
        for block in entry.passages.flatMap(\.blocks) {
            for file in block.assets where ids.contains(file.id) {
                try Task.checkCancellation()
                if block.kind == .audio {
                    let input = try media.reader(for: file)
                    defer { input.close() }
                    guard input.mediaSize > 0 else { throw JournalFailure.unavailableMedia }
                } else {
                    _ = try autoreleasepool { try media.thumbnail(file, pixels: 1) }
                }
            }
        }
    }

    /// Keep the provider grant open until this original is in the local vault.
    @concurrent static func importPhoto(_ url: URL, into media: MediaVault, access: UUID) async throws -> MediaFile {
        try Task.checkCancellation()
        guard media.session.openID == access else { throw CancellationError() }
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let selected = try DiaryImages.Selection(url)
        return try await selected.copy(into: media, access: access)
    }
}

/// The drawing sheet holds the first bitmap only until the inserted view owns
/// it. A weak handoff cannot keep a private image alive after either view closes.
@MainActor final class DesktopDrawingPreview {
    private static weak var pending: DesktopDrawingPreview?
    private let file: UUID
    private let access: UUID
    private let image: CGImage

    init(_ file: MediaFile, media: MediaVault, access: UUID) async throws {
        self.file = file.id
        self.access = access
        image = try await DesktopImages.shared.load(file, in: media, pixels: 1600)
        try Task.checkCancellation()
        guard media.session.openID == access else { throw CancellationError() }
        Self.pending = self
    }

    static func take(_ file: MediaFile, access: UUID) -> CGImage? {
        guard let pending, pending.access == access, pending.file == file.id else { return nil }
        Self.pending = nil
        return pending.image
    }
}

actor DesktopImages {
    static let shared = DesktopImages()

    func load(_ file: MediaFile, in media: MediaVault, pixels: Int) throws -> CGImage {
        try Task.checkCancellation()
        return try autoreleasepool { try media.thumbnail(file, pixels: pixels) }
    }
}

struct DesktopMediaButton: ButtonStyle {
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(focused ? WritingInk.gold : WritingInk.moon)
            .background {
                if focused { Capsule().fill(WritingInk.gold.opacity(0.1)) }
            }
            .opacity(!enabled ? 0.34 : configuration.isPressed ? 0.56 : 1)
    }
}

struct DesktopAttachment: View {
    let block: DiaryBlock
    let measure: PaperMeasure
    let media: MediaVault
    let editing: Bool
    var firstScreen: DesktopFirstScreen?
    var active = true
    var keepPhotos = false
    var prefetchPhotos = false
    @State private var presentation: DesktopPhoto?
    @State private var opening: Task<Void, Never>?
    @State private var pending: UUID?
    @Environment(\.writingImageFailures) private var imageFailures
    @State private var failed = false

    private var available: Bool { active && !media.session.locked }

    var body: some View {
        Group {
            // A compact spread hides one side without discarding its visible rows.
            // Playback and the gallery still belong only to the active side.
            if available || (keepPhotos && !media.session.locked) {
                switch block.kind {
                case .drawing, .photo:
                    DesktopPhotoLayout(rows: measure.rows(for: block)) {
                        ForEach(block.assets.enumerated(), id: \.element.id) { index, file in
                            DesktopThumbnail(file: file, media: media, firstScreen: firstScreen, drawing: block.kind == .drawing,
                                             prefetch: prefetchPhotos && active && !editing && block.kind == .photo,
                                             pending: pending == file.id, index: index, total: block.assets.count) {
                                show(file)
                            }
                        }
                    }
                    .id(imageFailures.map(ObjectIdentifier.init))
                    .id(media.session.openID)
                    .disabled(!active)
                case .audio:
                    ForEach(block.assets) { file in
                        if available { DesktopAudioClip(file: file, media: media) }
                        else { Color.clear.frame(height: 36) }
                    }
                case .text: EmptyView()
                }
            }
        }
        .privacySensitive()
        .sheet(item: $presentation) { item in
            if available {
                DesktopGallery(item: item, files: block.assets, media: media, drawing: block.kind == .drawing)
            }
        }
        .alert("暂时无法查看原图", isPresented: $failed) { Button("好") {} }
        .onChange(of: available) { _, value in if !value { close() } }
        .onChange(of: block.id) { close() }
        .onChange(of: block.assets) { close() }
        .onChange(of: editing) { close() }
        .onDisappear { close() }
    }

    private func close() {
        opening?.cancel()
        opening = nil
        pending = nil
        presentation = nil
        failed = false
    }

    private func show(_ file: MediaFile) {
        guard let access = media.session.openID, active else { return }
        opening?.cancel()
        let parent = NSApp.keyWindow
        let space = parent?.contentLayoutRect.size ?? CGSize(width: 920, height: 690)
        let size = CGSize(width: min(1540, max(320, space.width - 40)), height: min(1120, max(280, space.height - 56)))
        let scale = parent?.backingScaleFactor ?? 2
        let pixels = min(4096, Int(ceil(max(size.width, size.height) * scale)))
        pending = file.id
        opening = Task {
            defer { if !Task.isCancelled { pending = nil; opening = nil } }
            do {
                let image = try await DesktopImages.shared.load(file, in: media, pixels: pixels)
                guard !Task.isCancelled, access == media.session.openID else { return }
                presentation = DesktopPhoto(file: file, image: image, size: size)
            } catch {
                if !Task.isCancelled, access == media.session.openID {
                    imageFailures?.record(file.id)
                    failed = true
                }
            }
        }
    }
}

private struct DesktopPhotoLayout: Layout {
    let rows: [DiaryImages.Row]

    private func rectangles(width: CGFloat) -> [CGRect] {
        var y: CGFloat = 0
        var frames: [CGRect] = []
        for row in rows {
            let widths = row.photos.map { row.height * DiaryImages.ratio($0) }
            let total = widths.reduce(0, +) + CGFloat(widths.count - 1) * DiaryImages.gap
            var x = (width - total) / 2
            for w in widths {
                frames.append(CGRect(x: x, y: y, width: w, height: row.height))
                x += w + DiaryImages.gap
            }
            y += row.height + DiaryImages.gap
        }
        return frames
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 580
        return CGSize(width: width, height: rectangles(width: width).last?.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, rectangles(width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

private struct DesktopThumbnail: View {
    let file: MediaFile
    let media: MediaVault
    let firstScreen: DesktopFirstScreen?
    let drawing: Bool
    let prefetch: Bool
    let pending: Bool
    let index, total: Int
    let open: () -> Void
    @Environment(\.displayScale) private var scale
    @State private var image: CGImage?
    @Environment(\.writingImageFailures) private var imageFailures
    @State private var failed = false
    @State private var visible = false
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { bounds in
            let length = max(bounds.size.width, bounds.size.height)
            let pixels = DesktopFirstScreen.pixels(length, scale: scale)
            Button(action: open) {
                ZStack {
                    if let image = image ?? firstScreen?.image(file, access: media.session.openID) {
                        Image(decorative: image, scale: 1).resizable()
                            .colorMultiply(drawing ? WritingInk.strokes : .white)
                            .clipShape(RoundedRectangle(cornerRadius: drawing ? 0 : 10, style: .continuous))
                    } else if failed || firstScreen?.unavailable.contains(file.id) == true {
                        Label("图片不可用", systemImage: "photo.badge.exclamationmark")
                            .font(.footnote).foregroundStyle(WritingInk.moon)
                    } else {
                        RoundedRectangle(cornerRadius: 12).fill(WritingInk.gold.opacity(0.035))
                    }
                }
                .opacity(pending ? 0.77 : 1)
                .frame(width: bounds.size.width, height: bounds.size.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focused)
            .focusEffectDisabled()
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: 13).stroke(WritingInk.gold.opacity(0.53), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(drawing ? "查看手绘" : total > 1 ? "查看第\(index + 1)张照片，共\(total)张" : "查看照片")
            .task(id: visible ? pixels : nil) {
                guard visible, length > 1, let access = media.session.openID else { image = nil; return }
                if image == nil { image = firstScreen?.take(file, access: access) }
                if drawing, image == nil { image = DesktopDrawingPreview.take(file, access: access) }
                if let image, max(image.width, image.height) >= min(pixels, max(file.width, file.height)) { return }
                do {
                    let decoded = try await DesktopImages.shared.load(file, in: media, pixels: pixels)
                    try Task.checkCancellation()
                    guard access == media.session.openID else { return }
                    image = decoded
                    failed = false
                } catch {
                    if !Task.isCancelled, access == media.session.openID {
                        imageFailures?.record(file.id)
                        failed = true
                    }
                }
            }
        }
        .onGeometryChange(for: Bool.self) { geometry in
            guard let viewport = geometry.bounds(of: .scrollView) else { return true }
            let margin = prefetch ? min(600, viewport.height) : 96
            return viewport.insetBy(dx: -48, dy: -margin).intersects(CGRect(origin: .zero, size: geometry.size))
        } action: { visible = $0 }
        .onDisappear { image = nil }
    }
}

@MainActor @Observable
private final class DesktopPhoto: Identifiable {
    let id = UUID()
    var file: MediaFile
    var image: CGImage
    let size: CGSize

    init(file: MediaFile, image: CGImage, size: CGSize) {
        self.file = file
        self.image = image
        self.size = size
    }
}

private struct DesktopGallery: View {
    let item: DesktopPhoto
    let files: [MediaFile]
    let media: MediaVault
    let drawing: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var scale
    @State private var destination: Int?
    @Environment(\.writingImageFailures) private var imageFailures
    @State private var failed = false
    @State private var zoom = 0

    private var index: Int { files.firstIndex(where: { $0.id == item.file.id }) ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                if files.count > 1 {
                    button("上一张", "chevron.left") { move(-1) }
                        .keyboardShortcut(.leftArrow, modifiers: []).disabled((destination ?? index) == 0)
                    Text("\(index + 1) / \(files.count)").font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(WritingInk.moon.opacity(0.68))
                    button("下一张", "chevron.right") { move(1) }
                        .keyboardShortcut(.rightArrow, modifiers: []).disabled((destination ?? index) >= files.count - 1)
                }
                Spacer()
                button("缩小", "minus.magnifyingglass") { zoom -= 1 }.keyboardShortcut("-", modifiers: .command)
                button("放大", "plus.magnifyingglass") { zoom += 1 }.keyboardShortcut("=", modifiers: .command)
                button("关闭", "xmark") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .buttonStyle(DesktopMediaButton())
            .padding(.horizontal, 10)
            DesktopImageView(file: item.file, image: item.image, media: media, command: zoom)
                .colorMultiply(drawing ? WritingInk.strokes : .white)
                .padding([.horizontal, .bottom], 10)
        }
        .frame(width: item.size.width, height: item.size.height)
        .background(WritingInk.paper)
        .focusEffectDisabled()
        .privacySensitive()
        .task(id: destination) {
            guard let destination, files.indices.contains(destination), let access = media.session.openID else { return }
            let file = files[destination]
            let pixels = min(4096, Int(ceil(max(item.size.width, item.size.height) * scale)))
            do {
                let image = try await DesktopImages.shared.load(file, in: media, pixels: pixels)
                try Task.checkCancellation()
                guard access == media.session.openID else { return }
                item.file = file
                item.image = image
            } catch {
                if !Task.isCancelled, access == media.session.openID {
                    imageFailures?.record(file.id)
                    failed = true
                }
            }
        }
        .alert("暂时无法查看这张照片", isPresented: $failed) { Button("好") { destination = nil } }
    }

    private func move(_ delta: Int) {
        let next = (destination ?? index) + delta
        if files.indices.contains(next) { destination = next }
    }

    private func button(_ label: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 36, height: 40).contentShape(Circle())
        }.accessibilityLabel(label).help(label)
    }
}

private struct DesktopImageView: NSViewRepresentable {
    let file: MediaFile
    let image: CGImage
    let media: MediaVault
    let command: Int

    func makeNSView(context: Context) -> DesktopMagnifier { DesktopMagnifier(frame: .zero) }
    func updateNSView(_ view: DesktopMagnifier, context: Context) {
        view.show(file, image: image, media: media, command: command)
    }
    static func dismantleNSView(_ view: DesktopMagnifier, coordinator: ()) { view.releaseImage() }
}

/// Move the existing image immediately. Replace just the visible fraction after
/// the gesture settles, with all coordinates expressed in the upright picture.
private final class DesktopMagnifier: NSView {
    private let base = CALayer()
    private let detail = CALayer()
    private var reader = ImageRegionReader()
    private var request: Task<Void, Never>?
    private var file: MediaFile?
    private var image: CGImage?
    private var media: MediaVault?
    private var command = 0
    private var scale: CGFloat = 1
    private var offset = CGPoint.zero
    private var origin = CGPoint.zero
    private var anchor = CGPoint.zero
    private var region: CGRect?

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(base)
        base.addSublayer(detail)
        base.minificationFilter = .trilinear
        focusRingType = .none
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("原图")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func releaseImage() {
        request?.cancel()
        request = nil
        reader = ImageRegionReader()
        file = nil
        image = nil
        media = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer?.removeAllAnimations()
        base.removeAllAnimations()
        detail.removeAllAnimations()
        base.contents = nil
        detail.contents = nil
        region = nil
    }

    func show(_ file: MediaFile, image: CGImage, media: MediaVault, command: Int) {
        defer { self.command = command }
        if self.file?.id != file.id {
            releaseImage()
            self.file = file
            self.image = image
            self.media = media
            scale = 1
            offset = .zero
            base.contents = image
            arrange()
        } else if command != self.command {
            zoom(by: command > self.command ? 1.55 : 1 / 1.55, around: center, animate: true)
        }
    }

    private var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    override func layout() {
        super.layout()
        arrange()
    }

    private func arrange(animate: Bool = false) {
        request?.cancel()
        guard let file, let image, let media, let access = media.session.openID, !bounds.isEmpty else { return }
        let ratio = min(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height)) * scale
        let w = CGFloat(image.width) * ratio, h = CGFloat(image.height) * ratio
        let mx = max(0, (w - bounds.width) / 2), my = max(0, (h - bounds.height) / 2)
        offset = CGPoint(x: min(mx, max(-mx, offset.x)), y: min(my, max(-my, offset.y)))
        let frame = CGRect(x: center.x + offset.x - w / 2, y: center.y + offset.y - h / 2, width: w, height: h)
        CATransaction.begin()
        CATransaction.setDisableActions(!animate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        CATransaction.setAnimationDuration(0.2)
        base.frame = frame
        if let region { detail.frame = rectangle(region) }
        CATransaction.commit()
        setAccessibilityValue("\(Int((scale * 100).rounded()))%")
        window?.invalidateCursorRects(for: self)
        let density = window?.backingScaleFactor ?? 2
        guard scale > 1.01, max(image.width, image.height) < max(file.width, file.height),
              ratio * density > 1.03 else {
            region = nil
            detail.contents = nil
            return
        }
        let visible = frame.intersection(bounds)
        let area = CGRect(x: (visible.minX - frame.minX) / w, y: (visible.minY - frame.minY) / h,
                          width: visible.width / w, height: visible.height / h)
        let pixels = min(4096, Int(ceil(max(visible.width, visible.height) * density)))
        request = Task { [weak self, reader] in
            do {
                try await Task.sleep(for: .milliseconds(95))
                let chunks = ResourceLimits.current.limited ? 1 : 2
                let tile = try await reader.read(file, in: media, chunks: chunks) {
                    try DiaryImages.region($0, rect: area, maxPixels: pixels)
                }
                guard !Task.isCancelled, media.session.openID == access, let self else { return }
                region = area
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                detail.frame = rectangle(area)
                detail.contents = tile
                CATransaction.commit()
            } catch {
                // A failed detail pass leaves the last complete image at its exact zoom.
            }
        }
    }

    private func rectangle(_ area: CGRect) -> CGRect {
        let size = base.bounds.size
        return CGRect(x: area.minX * size.width, y: area.minY * size.height,
                      width: area.width * size.width, height: area.height * size.height)
    }

    private func zoom(by factor: CGFloat, around point: CGPoint, animate: Bool = false) {
        let next = max(1, min(10, scale * factor))
        let change = next / scale
        offset.x = offset.x * change + (point.x - center.x) * (1 - change)
        offset.y = offset.y * change + (point.y - center.y) * (1 - change)
        scale = next
        arrange(animate: animate)
    }

    override func resetCursorRects() {
        if scale > 1 { addCursorRect(bounds, cursor: .openHand) }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        zoom(by: scale > 1 ? 1 / scale : 2.5, around: convert(event.locationInWindow, from: nil), animate: true)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { smartMagnify(with: event) }
        origin = offset
        anchor = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard scale > 1 else { return }
        NSCursor.closedHand.set()
        let point = convert(event.locationInWindow, from: nil)
        offset = CGPoint(x: origin.x + point.x - anchor.x, y: origin.y + point.y - anchor.y)
        arrange()
    }

    override func mouseUp(with event: NSEvent) {
        if scale > 1 { NSCursor.openHand.set() }
    }

    override func scrollWheel(with event: NSEvent) {
        let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 22
        if event.modifierFlags.contains(.command) {
            zoom(by: exp(event.scrollingDeltaY * unit * 0.006), around: convert(event.locationInWindow, from: nil))
        } else if scale > 1 {
            offset.x += event.scrollingDeltaX * unit
            offset.y += event.scrollingDeltaY * unit
            arrange()
        } else {
            super.scrollWheel(with: event)
        }
    }
}
