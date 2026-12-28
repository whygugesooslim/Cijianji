import DiaryDomain
import SwiftUI
import PencilKit

final class DrawingCanvas: PKCanvasView {
    private let history = UndoManager()
    override var undoManager: UndoManager? { history }

    // Resize the viewport, never the strokes. Only drawing on a wider or
    // taller sheet adds paper; rotating by itself must not add blank space.
    private var paper = CGRect.null
    private var viewport = CGSize.zero

    func rememberPaper() {
        guard !bounds.isEmpty else { return }
        paper = paper.union(CGRect(origin: .zero, size: bounds.size))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !paper.isNull, viewport != bounds.size else { return }
        viewport = bounds.size
        contentSize = paper.union(CGRect(origin: .zero, size: viewport)).size
    }

    var exportBounds: CGRect { paper.isNull ? bounds : paper.union(drawing.bounds) }
}

struct SketchSheet: View {
    let vault: MediaVault
    let began: (Date) -> Void
    let insert: (MediaFile, Date) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var canvas = DrawingCanvas()
    @State private var beganAt: Date?
    @State private var canSave = false
    @State private var canUndo = false
    @State private var tone = InkTone.ivory
    @State private var erasing = false
    @State private var width: CGFloat = 3
    @State private var saving: Task<Void, Never>?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                control("取消手绘", "xmark") { dismiss() }
                    .accessibilityIdentifier("sketch.cancel")
                Spacer()
                control("撤销", "arrow.uturn.backward") {
                    canvas.undoManager?.undo()
                    canUndo = canvas.undoManager?.canUndo == true
                }
                .disabled(!canUndo)
                .accessibilityIdentifier("sketch.undo")
                control("插入手绘", "checkmark") { save() }
                    .disabled(!canSave)
                    .accessibilityIdentifier("sketch.save")
            }
            HandwritingCanvas(canvas: canvas, beganAt: $beganAt, canSave: $canSave, canUndo: $canUndo,
                              erasing: erasing, width: width, tone: tone)
                .colorMultiply(WritingInk.strokes)
                .accessibilityIdentifier("sketch.canvas")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    control("画笔", "pencil.tip", selected: !erasing) { erasing = false }
                    Slider(value: $width, in: 1...12).accessibilityLabel("笔迹粗细")
                        .tint(Color(uiColor: tone.color))
                    control("橡皮", "eraser", selected: erasing) { erasing = true }
                }
                InkColorPicker(selected: erasing ? nil : tone, drawing: true) { color in
                    tone = color
                    erasing = false
                }
            }
            .padding(.vertical, 6).padding(.horizontal, 12)
            .glassEffect(in: RoundedRectangle(cornerRadius: 29, style: .continuous))
            .padding(.horizontal, 8)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14).padding(.bottom, 8)
        .background(WritingInk.paper.ignoresSafeArea())
        .onChange(of: beganAt) { _, start in if let start { began(start) } }
        .disabled(saving != nil)
        .onDisappear { saving?.cancel() }
        .alert("手绘保存未完成，请重试", isPresented: $failed) { Button("好") {} }
    }

    private func control(_ name: String, _ icon: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .foregroundStyle(selected ? Color(uiColor: InkTone.gold.color) : Color.primary.opacity(0.8))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @concurrent static func png(_ drawing: PKDrawing, bounds: CGRect, traits: UITraitCollection) async throws -> Data {
        try Task.checkCancellation()
        return try autoreleasepool {
            // Use the entire sheet, including its transparent margin and the
            // canvas's light ink appearance, regardless of the current theme.
            let scale = min(3, 2400 / max(bounds.width, bounds.height))
            var bytes: Data?
            traits.performAsCurrent {
                bytes = drawing.image(from: bounds, scale: scale).pngData()
            }
            guard let bytes else { throw CocoaError(.fileWriteUnknown) }
            return bytes
        }
    }

    private func save() {
        guard saving == nil, !canvas.bounds.isEmpty else { return }
        let drawing = canvas.drawing
        guard !drawing.strokes.isEmpty else { return }
        let time = beganAt ?? Date(), bounds = canvas.exportBounds, traits = canvas.traitCollection
        vault.beginWriteActivity()
        saving = Task {
            defer { vault.endWriteActivity() }
            do {
                let bytes = try await Self.png(drawing, bounds: bounds, traits: traits)
                let file = try await DiaryImages.store(bytes, in: vault, drawing: true)
                do {
                    try Task.checkCancellation()
                    try await insert(file, time)
                } catch {
                    // The canvas still owns the original strokes. This attempt
                    // produced an unreferenced file and the user can retry.
                    try? vault.removeOriginal(at: vault.url(for: file))
                    throw error
                }
                dismiss()
            } catch {
                if !Task.isCancelled { failed = true }
                saving = nil
            }
        }
    }
}

private struct HandwritingCanvas: UIViewRepresentable {
    let canvas: DrawingCanvas
    @Binding var beganAt: Date?
    @Binding var canSave: Bool
    @Binding var canUndo: Bool
    let erasing: Bool
    let width: CGFloat
    let tone: InkTone

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        canvas.drawingPolicy = .anyInput
        // Keep PencilKit from inverting the stored strokes. Only their on-screen composite changes.
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.bounces = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = false
        canvas.undoManager?.levelsOfUndo = 48
        canvas.accessibilityIdentifier = "sketch.canvas"
        canvas.isAccessibilityElement = true
        canvas.accessibilityLabel = "手绘画布"
        canvas.accessibilityTraits = .allowsDirectInteraction
        canvas.delegate = context.coordinator
        return canvas
    }

    static func dismantleUIView(_ view: PKCanvasView, coordinator: Coordinator) {
        view.delegate = nil
        view.undoManager?.removeAllActions()
    }

    func updateUIView(_ view: PKCanvasView, context: Context) {
        let previous = context.coordinator.owner
        if !context.coordinator.initialized || previous.erasing != erasing || previous.width != width || previous.tone != tone {
            if erasing { view.tool = PKEraserTool(.bitmap) }
            else { view.tool = PKInkingTool(.pen, color: tone.storedColor, width: width) }
            context.coordinator.initialized = true
        }
        context.coordinator.owner = self
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var owner: HandwritingCanvas
        var initialized = false

        init(_ owner: HandwritingCanvas) { self.owner = owner }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            guard !owner.erasing else { return }
            if SkyPlatform.largeScreen { owner.canvas.rememberPaper() }
            if owner.beganAt == nil { owner.beganAt = Date() }
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            owner.canSave = !canvasView.drawing.strokes.isEmpty
            Task { @MainActor [weak self, weak canvasView] in
                self?.owner.canUndo = canvasView?.undoManager?.canUndo == true
            }
        }
    }
}
