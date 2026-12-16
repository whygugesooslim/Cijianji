import SwiftUI
import ImageIO
import UniformTypeIdentifiers

extension MediaVault {
    func imageSource(_ file: MediaFile) throws -> CGImageSource? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        if try session.read() == nil {
            return CGImageSourceCreateWithURL(url(for: file) as CFURL, options)
        }
        return CGImageSourceCreateWithData(try load(file) as CFData, options)
    }
}

enum DiaryImages {
    /// Keep the provider's bytes, including the original orientation and color profile.
    @concurrent static func store(_ data: Data, in vault: MediaVault, drawing: Bool = false) async throws -> MediaFile {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let rotated = ((properties[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
        let suffix = UTType(type)?.preferredFilenameExtension ?? "img"
        let file = MediaFile(name: (drawing ? "手绘." : "照片.") + suffix,
                             width: rotated ? height : width, height: rotated ? width : height)
        try Task.checkCancellation()
        try vault.save(data, as: file)
        return file
    }

    @concurrent static func load(_ file: MediaFile, in vault: MediaVault, pixels: Int) async throws -> CGImage {
        try Task.checkCancellation()
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = try vault.imageSource(file) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try Task.checkCancellation()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try Task.checkCancellation()
        return image
    }

    static func ratio(_ file: MediaFile) -> CGFloat {
        guard file.width > 0 && file.height > 0 else { return 1 }
        return CGFloat(file.width) / CGFloat(file.height)
    }

    struct Row {
        let photos: [MediaFile]
        let height: CGFloat
    }

    static let gap: CGFloat = 5

    /// Keep the original order and fit every row to the same two edges.
    static func rows(_ files: [MediaFile], width: CGFloat) -> [Row] {
        let maxHeight = width * 1.55
        let narrow: CGFloat = 1 / 1.55
        var rows: [[MediaFile]] = [], current: [MediaFile] = []
        var sum: CGFloat = 0
        for file in files {
            let aspect = ratio(file)
            if current.count == 3 || (sum >= narrow && (sum + aspect > 3.4 || aspect > 2 || sum > 2)) {
                rows.append(current)
                current = []
                sum = 0
            }
            current.append(file)
            sum += aspect
        }
        guard !current.isEmpty else { return [] }
        // Avoid stranding a tall phone photo by itself after a landscape row.
        if sum < narrow, current.count < 3, var previous = rows.popLast() {
            current.insert(previous.removeLast(), at: 0)
            if !previous.isEmpty { rows.append(previous) }
        }
        rows.append(current)
        // Extremely tall sets may need a narrower rectangle. Limit the whole set
        // together rather than pinching just one row.
        let aspects = rows.map { $0.reduce(CGFloat.zero) { $0 + ratio($1) } }
        let gaps = rows.map { CGFloat($0.count - 1) * gap }
        let fitted = rows.indices.reduce(width) { min($0, maxHeight * aspects[$1] + gaps[$1]) }
        return rows.indices.map { i in
            Row(photos: rows[i], height: max(0, fitted - gaps[i]) / aspects[i])
        }
    }
}

struct DiaryThumbnail: View {
    let file: MediaFile
    let vault: MediaVault
    let size: CGSize
    let drawing: Bool
    @Environment(\.displayScale) private var scale
    @Environment(\.scenePhase) private var phase
    @Environment(PrivacyLock.self) private var lock: PrivacyLock?
    @State private var image: CGImage?
    @State private var failed = false
    @State private var visible = false

    var body: some View {
        let needed = visible && phase != .background && lock?.covered != true
        let radius = min(17, min(size.width, size.height) * 0.12)
        let outline = RoundedRectangle(cornerRadius: drawing ? 0 : radius, style: .continuous)
        Group {
            if let image {
                Image(decorative: image, scale: scale)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .colorMultiply(drawing ? WritingInk.strokes : .white)
                    .clipShape(outline)
            } else if failed {
                Label("图片不可用", systemImage: "photo.badge.exclamationmark")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if needed {
                ProgressView().controlSize(.small)
            } else {
                Color.clear
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(.contextMenuPreview, outline)
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .onChange(of: needed) { _, value in if !value { image = nil } }
        .task(id: needed) {
            guard needed else { return }
            failed = false
            let pixels = min(1600, Int(ceil(max(size.width, size.height) * scale)))
            do {
                let thumbnail = try await DiaryImages.load(file, in: vault, pixels: max(1, pixels))
                try Task.checkCancellation()
                image = thumbnail
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onDisappear { image = nil }
    }
}

struct ImageViewer: View {
    let file: MediaFile
    let vault: MediaVault
    let drawing: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(PrivacyLock.self) private var lock: PrivacyLock?
    @State private var content: CGImage?
    @State private var failed = false
    @State private var pixelLimit = 2880

    var body: some View {
        let needed = phase != .background && lock?.covered != true
        ZStack {
            (scheme == .dark ? Color.black : WritingInk.paper).ignoresSafeArea()
            // Leave the scroll view and its zoom position alive when its bitmap is evicted.
            PhotoZoom(image: content)
                .colorMultiply(drawing ? WritingInk.strokes : .white)
            if failed {
                Text("图片不可用").font(.footnote).foregroundStyle(.secondary)
            } else if content == nil && needed {
                ProgressView()
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15))
                    .frame(width: 44, height: 44)
                    .glassEffect(in: Circle())
            }
            .accessibilityLabel("关闭图片")
            .accessibilityIdentifier("media.close")
            .padding(12)
        }
        .onChange(of: needed) { _, value in if !value { content = nil } }
        .onDisappear { content = nil }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            guard !failed, pixelLimit > 1600 else { return }
            if let content, max(content.width, content.height) <= 1600 { return }
            content = nil
            pixelLimit = 1600
        }
        .task(id: needed ? pixelLimit : 0) {
            guard needed else { return }
            failed = false
            do {
                let image = try await DiaryImages.load(file, in: vault, pixels: pixelLimit)
                try Task.checkCancellation()
                content = image
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    private struct PhotoZoom: UIViewRepresentable {
        let image: CGImage?

        func makeUIView(context: Context) -> ZoomView {
            let view = ZoomView()
            view.photo.contentMode = .scaleAspectFit
            view.addSubview(view.photo)
            view.delegate = view
            view.maximumZoomScale = 5
            view.showsVerticalScrollIndicator = false
            view.showsHorizontalScrollIndicator = false
            let doubleTap = UITapGestureRecognizer(target: view, action: #selector(ZoomView.zoomIn(_:)))
            doubleTap.numberOfTapsRequired = 2
            view.addGestureRecognizer(doubleTap)
            return view
        }

        func updateUIView(_ uiView: ZoomView, context: Context) {
            if uiView.photo.image?.cgImage !== image {
                uiView.photo.image = image.map { UIImage(cgImage: $0) }
            }
        }

        final class ZoomView: UIScrollView, UIScrollViewDelegate {
            let photo = UIImageView()
            private var previousSize = CGSize.zero

            override func layoutSubviews() {
                super.layoutSubviews()
                if bounds.size != previousSize {
                    previousSize = bounds.size
                    zoomScale = 1
                    photo.frame = CGRect(origin: .zero, size: bounds.size)
                    contentSize = bounds.size
                }
            }

            func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

            @objc func zoomIn(_ tap: UITapGestureRecognizer) {
                if zoomScale > 1 {
                    setZoomScale(1, animated: true)
                    return
                }
                let point = tap.location(in: photo)
                let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
                zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                width: size.width, height: size.height), animated: true)
            }
        }
    }
}
