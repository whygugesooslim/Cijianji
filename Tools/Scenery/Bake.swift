// macOS only. Reproduce the seven full-size portraits and the three silent
// loops once per artwork revision. No image synthesis runs in the chooser.
import AVFoundation
import CoreGraphics
import ImageIO
import Metal

private let width = 1440, height = 3132, frames = 144
private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
private let resources = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
private let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
private let tilesOnly = CommandLine.arguments.last == "tiles"

private enum Failure: Error { case source(String), invalidImage, texture, video(String), frame(Int) }

private func input(_ name: String) throws -> CGImage {
    let url = resources.appendingPathComponent(name + ".avif")
    guard let data = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(data, 0, nil)
    else { throw Failure.source(name) }
    return image
}

private func canvas(_ w: Int, _ h: Int) throws -> CGContext {
    guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                                  space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw Failure.invalidImage }
    context.interpolationQuality = .high
    return context
}

private func firstLight() throws -> CGImage {
    // The painter includes the pullback margins. Save just the visible span.
    let full = SkyCanvas.width(for: width)
    let scene = try canvas(full, height)
    let lines = (0..<height).map { row in
        let point = FirstLightMap.opening(at: (CGFloat(row) + 0.5) / CGFloat(height))
        return SkyLightRow(current: point, previous: point, transition: 1)
    }
    let rect = CGRect(x: (full - width) / 2, y: 0, width: width, height: height)
    guard let pixels = scene.data?.assumingMemoryBound(to: UInt8.self),
          FirstLightMap.paint(pixels, width: full, rows: lines, firstRow: 0),
          let opening = scene.makeImage()?.cropping(to: rect) else { throw Failure.invalidImage }
    return opening
}

private func jpeg(_ image: CGImage, _ name: String) throws {
    let url = output.appendingPathComponent("Arc" + name + ".jpg")
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)
    else { throw Failure.source(name) }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.97] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw Failure.source(name) }
}

private func portrait(_ name: String, _ image: CGImage, moving: Bool) throws {
    guard image.width == width, image.height == height else { throw Failure.source(name) }
    let page = try canvas(width, height)
    page.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let still = page.makeImage() else { throw Failure.invalidImage }
    if !tilesOnly { try jpeg(still, name) }

    let card = try canvas(480, 332)
    card.translateBy(x: 240, y: 166)
    if !moving { card.rotate(by: .pi/2) }
    let scale = moving ? 480.0/CGFloat(width) : 332.0/CGFloat(width)
    let center: CGFloat = moving ? (name == "Fragments" ? 0.421 : 0.335) : 0.5
    card.scaleBy(x: scale, y: scale)
    card.draw(still, in: CGRect(x: -CGFloat(width)/2, y: -CGFloat(height)*(1-center),
                                width: CGFloat(width), height: CGFloat(height)))
    guard let tile = card.makeImage() else { throw Failure.invalidImage }
    try jpeg(tile, name + "Tile")
}

private func movie(_ name: String, rate: Int, paint: (Int, UnsafeMutableRawPointer, Int) throws -> Void) async throws {
    // Desktop uses the live renderer. Only its thumbnail needs frame zero.
    if tilesOnly {
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let page = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: width * 4, space: rgb, bitmapInfo: format),
              let pixels = page.data else { throw Failure.invalidImage }
        try paint(0, pixels, page.bytesPerRow)
        guard let image = page.makeImage() else { throw Failure.invalidImage }
        return try portrait(name, image, moving: true)
    }
    let url = output.appendingPathComponent("Arc" + name + ".mp4")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: rate * 1_000_000,
                                           AVVideoExpectedSourceFrameRateKey: 24,
                                           AVVideoMaxKeyFrameIntervalKey: frames]
    ])
    let buffers = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
    ])
    guard writer.canAdd(input) else { throw Failure.video(name) }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? Failure.video(name) }
    writer.startSession(atSourceTime: .zero)
    guard let pool = buffers.pixelBufferPool else { throw Failure.video(name) }

    for frame in 0..<frames {
        let deadline = ContinuousClock.now + .seconds(30)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, .now < deadline else { throw writer.error ?? Failure.frame(frame) }
            try await Task.sleep(for: .milliseconds(2))
        }
        try autoreleasepool {
            var value: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &value) == kCVReturnSuccess,
                  let buffer = value, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess
            else { throw Failure.frame(frame) }
            do {
                defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                guard let data = CVPixelBufferGetBaseAddress(buffer) else { throw Failure.frame(frame) }
                let stride = CVPixelBufferGetBytesPerRow(buffer)
                try paint(frame, data, stride)
                // Read the renderer's sRGB pixels before compression. Extracting
                // an image from the 709 movie would apply a second transfer curve.
                if frame == 0 {
                    let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
                    guard let still = CGContext(data: data, width: width, height: height, bitsPerComponent: 8,
                                                bytesPerRow: stride, space: rgb, bitmapInfo: format)?.makeImage()
                    else { throw Failure.invalidImage }
                    try portrait(name, still, moving: true)
                }
            }
            guard buffers.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 24))
            else { throw writer.error ?? Failure.frame(frame) }
        }
    }
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? Failure.video(name) }
}

private func rivers() async throws {
    let gpu = try WaterLight()
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                             height: height, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = [.renderTarget, .shaderRead]
    let source = try input("Bed")
    let bed = try canvas(source.width, source.height)
    bed.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
    guard let bytes = bed.data, let floor = WaterLight.upload(gpu.device, source.width, source.height, bytes),
          let surface = gpu.intermediate(width: width, height: height),
          let target = gpu.device.makeTexture(descriptor: descriptor)
    else { throw Failure.texture }
    for glass in [false, true] {
        try await movie(glass ? "Crystal" : "Water", rate: glass ? 24 : 16) { frame, buffer, stride in
            let angle = Float(frame)/Float(frames)*2*Float.pi
            // Bed contains only the top 3312 rows of the 7972-row painting.
            let scene = WaterLight.Scene(projection: SIMD4(0.5,0.5,1,0), light: SIMD4(angle, glass ? 1 : 0,0,0),
                                         window: SIMD4(-35/1174, 1, (1174/2989)*7972/Float(source.height), 1))
            guard let command = gpu.draw(scene, bed: floor, light: surface, into: target) else { throw Failure.texture }
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else { throw command.error ?? Failure.frame(frame) }
            target.getBytes(buffer, bytesPerRow: stride, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
    }
}

@main struct Bake {
    static func main() async throws {
        try autoreleasepool { try portrait("Starlight", firstLight(), moving: false) }
        for name in ["Cloud", "Galaxy", "Nebula"] {
            try autoreleasepool { try portrait(name, input(name), moving: false) }
        }
        try await rivers()
        try await movie("Fragments", rate: 8) { frame, buffer, stride in
            arc_fragments(buffer.assumingMemoryBound(to: UInt8.self), Int32(stride), Int32(frame), Int32(frames))
        }
    }
}
