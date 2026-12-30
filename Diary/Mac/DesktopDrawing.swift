import DiaryDomain
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Keep stroke coordinates in paper units through window resizing. The original
/// transparent sheet, including its margins, is the same PNG the mobile reader uses.
struct DesktopStroke: Sendable {
    static let sheet = CGSize(width: 960, height: 624)
    let tone: InkTone
    let width: CGFloat
    let erasing: Bool
    var points: [CGPoint]

    func draw(in context: CGContext) {
        guard let start = points.first, let last = points.last else { return }
        let color = tone.storedColor.cgColor
        context.saveGState()
        defer { context.restoreGState() }
        context.setBlendMode(erasing ? .clear : .normal)
        if points.count == 1 {
            context.setFillColor(color)
            context.fillEllipse(in: CGRect(x: start.x - width / 2, y: start.y - width / 2, width: width, height: width))
            return
        }
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.beginPath()
        context.move(to: start)
        for (a, b) in zip(points, points.dropFirst()) {
            context.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
        }
        context.addLine(to: last)
        context.strokePath()
    }

    @concurrent static func png(_ marks: [DesktopStroke]) async throws -> Data {
        try Task.checkCancellation()
        let scale: CGFloat = 2400 / sheet.width
        let width = Int(sheet.width * scale), height = Int(sheet.height * scale)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        for mark in marks {
            try Task.checkCancellation()
            mark.draw(in: context)
        }
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        try Task.checkCancellation()
        return data as Data
    }
}

struct DesktopDrawing: View {
    let media: MediaVault
    var active = true
    let began: (Date) -> Void
    let ended: (Date) -> Void
    let insert: @MainActor (MediaFile, Date) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var strokes: [DesktopStroke] = []
    @State private var redo: [DesktopStroke] = []
    @State private var live: DesktopStroke?
    @State private var start: Date?
    @State private var tone = InkTone.ivory
    @State private var width: CGFloat = 3
    @State private var erasing = false
    @State private var prepared: DesktopDrawingPreview?
    @State private var saving: Task<Void, Never>?
    @State private var failed = false

    private var canInsert: Bool { live == nil && start != nil && strokes.contains { !$0.erasing } }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                control("取消手绘", "xmark") { dismiss() }
                    .accessibilityIdentifier("sketch.cancel").keyboardShortcut(.cancelAction)
                Spacer()
                control("撤销", "arrow.uturn.backward") {
                    if let mark = strokes.popLast() { redo.append(mark) }
                }
                .accessibilityIdentifier("sketch.undo")
                .keyboardShortcut("z").disabled(strokes.isEmpty || live != nil)
                control("重做", "arrow.uturn.forward") {
                    if let mark = redo.popLast() { strokes.append(mark) }
                }
                .accessibilityIdentifier("sketch.redo")
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(redo.isEmpty || live != nil)
                Spacer()
                control("插入手绘", "checkmark", selected: canInsert, action: save)
                    .accessibilityIdentifier("sketch.save")
                    .keyboardShortcut(.defaultAction).disabled(!canInsert)
            }
            if active && !media.session.locked {
                paper
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { pen; colors }
                VStack(spacing: 0) { pen; colors }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
            .modifier(WritingGlass(shape: RoundedRectangle(cornerRadius: 26, style: .continuous)))
        }
        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 15)
        .frame(minWidth: 330, idealWidth: 864, minHeight: 370, idealHeight: 660)
        .background(WritingInk.paper)
        .buttonStyle(DesktopMediaButton())
        .focusEffectDisabled()
        .tint(WritingInk.gold)
        .privacySensitive()
        .disabled(saving != nil || !active)
        .interactiveDismissDisabled(saving != nil)
        .onChange(of: active) { _, visible in
            // The canvas can disappear before DragGesture reports the end of a stroke.
            // Keep completed strokes and the undo history until the sheet itself closes.
            guard !visible, live != nil else { return }
            live = nil
            if strokes.isEmpty, redo.isEmpty, let start { ended(start); self.start = nil }
        }
        .onDisappear { clear() }
        .alert("手绘保存未完成，请重试", isPresented: Binding(
            get: { active && failed }, set: { failed = $0 }
        )) { Button("好") {} }
    }

    private var paper: some View {
        GeometryReader { bounds in
            let scale = max(0.01, bounds.size.width / DesktopStroke.sheet.width)
            Canvas { canvas, _ in
                canvas.withCGContext { context in
                    context.scaleBy(x: scale, y: scale)
                    for mark in strokes { mark.draw(in: context) }
                    live?.draw(in: context)
                }
            }
            .colorMultiply(WritingInk.strokes)
            .background(WritingInk.glass.opacity(0.36))
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { event in
                    guard active, saving == nil else { return }
                    let point = CGPoint(x: event.location.x / scale, y: event.location.y / scale)
                    if let last = live?.points.last {
                        if hypot(point.x - last.x, point.y - last.y) >= 0.35 { live?.points.append(point) }
                    } else {
                        guard !erasing || start != nil else { return }
                        if start == nil { start = event.time; began(event.time) }
                        live = DesktopStroke(tone: tone, width: erasing ? max(16, width * 4) : width,
                                             erasing: erasing, points: [point])
                    }
                }
                .onEnded { _ in
                    if let live { strokes.append(live); redo.removeAll() }
                    live = nil
                })
        }
        .aspectRatio(DesktopStroke.sheet.width / DesktopStroke.sheet.height, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("手绘画布")
        .accessibilityIdentifier("sketch.canvas")
    }

    private var pen: some View {
        HStack(spacing: 3) {
            control("画笔", "pencil.tip", selected: !erasing) { erasing = false }
            Slider(value: $width, in: 1...12).frame(width: 122).accessibilityLabel("笔迹粗细")
            control("橡皮", "eraser", selected: erasing) { erasing = true }
        }
    }

    private var colors: some View {
        InkColorPicker(selected: erasing ? nil : tone, drawing: true) { chosen in
            tone = chosen
            erasing = false
        }.frame(width: 248)
    }

    private func control(_ name: String, _ icon: String, selected: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .foregroundStyle(selected ? WritingInk.gold : WritingInk.moon.opacity(0.78))
                .frame(width: 36, height: 38)
                .contentShape(Circle())
        }
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(name)
    }

    private func clear() {
        saving?.cancel()
        prepared = nil
        live = nil
        strokes.removeAll()
        redo.removeAll()
        if let start, saving == nil { ended(start) }
        start = nil
    }

    private func save() {
        guard active, let start, canInsert, saving == nil, prepared == nil, let access = media.session.openID else { return }
        media.beginWriteActivity()
        saving = Task { [strokes] in
            defer {
                media.endWriteActivity()
                saving = nil
                if self.start == nil { ended(start) }
            }
            do {
                let bytes = try await DesktopStroke.png(strokes)
                let writer = try media.borrowing(access)
                let file = try await DiaryImages.store(bytes, in: writer, drawing: true)
                do {
                    try Task.checkCancellation()
                    guard media.session.openID == access else { throw CancellationError() }
                    prepared = try await DesktopDrawingPreview(file, media: media, access: access)
                    try await insert(file, start)
                } catch {
                    prepared = nil
                    try? media.removeOriginal(at: media.url(for: file))
                    throw error
                }
                if !Task.isCancelled, media.session.openID == access { dismiss() }
            } catch {
                if !Task.isCancelled && media.session.openID == access { failed = true }
            }
        }
    }
}
