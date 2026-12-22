import AudioToolbox
import AVFAudio
import Synchronization
import SwiftUI

private func audioTime(_ seconds: TimeInterval) -> String {
    let value = Int(min(604_800, max(0, seconds)))
    return String(format: "%d:%02d", value / 60, value % 60)
}

private struct Waveform: View {
    let levels: [Float]
    let progress: Double

    var body: some View {
        Canvas { context, size in
            let count = min(128, max(1, Int(size.width / 3.4)))
            let gap = size.width / CGFloat(count)
            for index in 0..<count {
                let sample = index * levels.count / count
                let value = levels.isEmpty ? 0 : min(1, max(0, CGFloat(levels[sample])))
                let height = max(1.8, value * (size.height - 4))
                let rect = CGRect(x: gap * (CGFloat(index) + 0.5) - 0.9, y: (size.height - height) / 2,
                                  width: 1.8, height: height)
                let color = Double(index) / Double(count) < progress
                    ? Color(uiColor: InkTone.gold.color) : Color.primary.opacity(0.42)
                context.fill(Path(roundedRect: rect, cornerRadius: 0.9), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

private final class AudioStreamContext {
    let reader: MediaSliceReader
    private let firstFailure = Mutex<Error?>(nil)
    var failure: Error? { firstFailure.withLock { $0 } }
    func fail(_ error: Error) {
        firstFailure.withLock { if $0 == nil { $0 = error } }
    }
    init(reader: MediaSliceReader) { self.reader = reader }
}

// AudioFile borrows its callback context. Keep it alive through both close
// calls, including when opening the stream fails partway through.
private final class AudioStreamHandles {
    let context: AudioStreamContext
    var file: AudioFileID?
    var wrapped: ExtAudioFileRef?

    init(_ reader: MediaSliceReader) { context = AudioStreamContext(reader: reader) }

    deinit {
        if let wrapped { ExtAudioFileDispose(wrapped) }
        if let file { AudioFileClose(file) }
        context.reader.close()
    }
}

// After construction only the serial queue touches the file handles.
// Cache controls go directly to the reader's mutex-protected state.
private final class AudioStreamDecoder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Diary.AudioStream", qos: .userInitiated)
    let clientFormat: AVAudioFormat
    let totalFrames: Int64
    let duration: TimeInterval
    private let reader: MediaSliceReader
    private var handles: AudioStreamHandles?

    init(file: MediaFile, in vault: MediaVault, maxCachedChunks: Int) throws {
        let slice = try vault.reader(for: file, maxCachedChunks: maxCachedChunks)
        let handles = AudioStreamHandles(slice)
        let context = handles.context
        let opaque = Unmanaged.passUnretained(context).toOpaque()
        var openedFile: AudioFileID?
        let readProc: AudioFile_ReadProc = { client, position, requestCount, buffer, actualCount in
            let ctx = Unmanaged<AudioStreamContext>.fromOpaque(client).takeUnretainedValue()
            guard position >= 0 else {
                actualCount.pointee = 0
                return kAudioFilePositionError
            }
            let offset = UInt64(position)
            if offset >= ctx.reader.mediaSize {
                actualCount.pointee = 0
                return kAudioFileEndOfFileError
            }
            do {
                let data = try ctx.reader.read(offset: offset, count: Int(requestCount))
                if data.isEmpty {
                    actualCount.pointee = 0
                    return kAudioFileEndOfFileError
                }
                data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: data.count)
                actualCount.pointee = UInt32(data.count)
                let nextChunk = Int(offset / UInt64(FileFrames.chunk)) + 1
                ctx.reader.prefetchChunk(nextChunk)
                return noErr
            } catch {
                ctx.fail(error)
                actualCount.pointee = 0
                return kAudioFileUnspecifiedError
            }
        }
        let sizeProc: AudioFile_GetSizeProc = { client in
            Int64(Unmanaged<AudioStreamContext>.fromOpaque(client).takeUnretainedValue().reader.mediaSize)
        }
        var status = AudioFileOpenWithCallbacks(opaque, readProc, nil, sizeProc, nil, kAudioFileM4AType, &openedFile)
        if status != noErr {
            status = AudioFileOpenWithCallbacks(opaque, readProc, nil, sizeProc, nil, 0, &openedFile)
        }
        guard status == noErr, let openedFile else {
            throw context.failure ?? CocoaError(.fileReadCorruptFile)
        }
        handles.file = openedFile

        var wrapped: ExtAudioFileRef?
        let wrapStatus = ExtAudioFileWrapAudioFileID(openedFile, false, &wrapped)
        guard wrapStatus == noErr, let wrapped else {
            throw context.failure ?? CocoaError(.fileReadCorruptFile)
        }
        handles.wrapped = wrapped

        var sourceASBD = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard ExtAudioFileGetProperty(wrapped, kExtAudioFileProperty_FileDataFormat, &asbdSize, &sourceASBD) == noErr else {
            throw context.failure ?? CocoaError(.fileReadCorruptFile)
        }
        var frameCount: Int64 = 0
        var countSize = UInt32(MemoryLayout<Int64>.size)
        guard ExtAudioFileGetProperty(wrapped, kExtAudioFileProperty_FileLengthFrames, &countSize, &frameCount) == noErr,
              frameCount > 0 else {
            throw context.failure ?? CocoaError(.fileReadCorruptFile)
        }

        let rate = sourceASBD.mSampleRate > 0 ? sourceASBD.mSampleRate : 44_100
        let channels = max(1, sourceASBD.mChannelsPerFrame)
        guard let pcmFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels) else {
            throw context.failure ?? CocoaError(.fileReadCorruptFile)
        }
        var clientASBD = pcmFormat.streamDescription.pointee
        let setStatus = ExtAudioFileSetProperty(wrapped, kExtAudioFileProperty_ClientDataFormat,
                                                UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientASBD)
        guard setStatus == noErr else {
            throw context.failure ?? CocoaError(.fileReadCorruptFile)
        }

        self.reader = slice
        self.handles = handles
        self.clientFormat = pcmFormat
        self.totalFrames = frameCount
        self.duration = Double(frameCount) / rate
    }

    var cachedBytes: Int { reader.cachedBytes }

    func setCacheLimit(_ limit: Int) {
        reader.setCacheLimit(limit)
    }

    // Prime the same short queue on first play and after a seek. All calls
    // into ExtAudioFile, including disposal, run on this decoder's queue.
    func prime(at frame: Int64) async throws -> (buffers: [AVAudioPCMBuffer], eof: Bool) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    try seek(toFrame: frame)
                    var buffers = [AVAudioPCMBuffer]()
                    for _ in 0..<3 {
                        guard let buffer = try readBuffer() else { break }
                        buffers.append(buffer)
                    }
                    continuation.resume(returning: (buffers, buffers.count < 3))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func seek(toFrame frame: Int64) throws {
        guard let handles, let extFile = handles.wrapped else { throw JournalFailure.busy }
        let clamped = max(0, min(totalFrames, frame))
        let status = ExtAudioFileSeek(extFile, clamped)
        if let err = handles.context.failure { throw err }
        guard status == noErr else { throw JournalFailure.invalid }
    }

    private func readBuffer(frameCount: AVAudioFrameCount = 8192) throws -> AVAudioPCMBuffer? {
        guard let handles, let extFile = handles.wrapped else { throw JournalFailure.busy }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: clientFormat, frameCapacity: frameCount) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        buffer.frameLength = frameCount
        var count = frameCount
        let status = ExtAudioFileRead(extFile, &count, buffer.mutableAudioBufferList)
        if let err = handles.context.failure { throw err }
        guard status == noErr else { throw JournalFailure.invalid }
        guard count > 0 else { return nil }
        buffer.frameLength = count
        return buffer
    }

    func nextBuffer() async throws -> AVAudioPCMBuffer? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try self.readBuffer()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    func close() {
        queue.async { self.handles = nil }
    }
}

// The main actor owns a live player. Once paused, only the cleanup queue
// touches the node until drained. Waiting for scheduled buffer callbacks in
// AVAudioPlayerNode.stop on the main thread can stall a drag for several frames.
private final class PlaybackOutput: @unchecked Sendable {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    private let cleanup = DispatchQueue(label: "Diary.AudioOutput", qos: .default)

    init(format: AVAudioFormat) {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
    }

    func silence(suspending: Bool) {
        // The live output belongs to the main actor until we hand it off.
        if suspending { engine.pause() }
        player.pause()
        cleanup.async { self.player.stop() }
    }

    // A pause can interrupt a seek before player.stop has finished. Keep
    // both node and engine on this queue until resumeOutput drains it.
    func suspendAfterSeek() { cleanup.async { self.engine.pause() } }

    func drained() async {
        await withCheckedContinuation { done in cleanup.async { done.resume() } }
    }

    func retire() { cleanup.async { self.engine.stop() } }
}

private final class PlaybackResources {
    var observers: [NSObjectProtocol] = []
    var pauseRetention: Task<Void, Never>?
    var seekTask: Task<Void, Never>?
    var pumpTask: Task<Void, Never>?
    var output: PlaybackOutput?
    var paused: PlaybackOutput?
    var stream: AudioStreamDecoder?

    func silence(suspending: Bool = true) {
        guard let output else {
            if suspending { paused?.suspendAfterSeek() }
            return
        }
        self.output = nil
        paused = output
        output.silence(suspending: suspending)
    }

    func stopOutput() {
        if output != nil { silence() }
        paused?.retire()
        paused = nil
    }

    deinit {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        pauseRetention?.cancel()
        seekTask?.cancel()
        pumpTask?.cancel()
        stopOutput()
        stream?.close()
    }
}

/// Encrypted clips stream chunk-by-chunk in memory without any plaintext playback file on disk.
@MainActor @Observable
final class DiaryPlayback {
    @ObservationIgnored private let resources = PlaybackResources()
    private var player: AVAudioPlayerNode? { resources.output?.player }
    private var stream: AudioStreamDecoder? {
        get { resources.stream }
        set { resources.stream = newValue }
    }
    private var pauseRetention: Task<Void, Never>? {
        get { resources.pauseRetention }
        set { resources.pauseRetention = newValue }
    }
    private var seekTask: Task<Void, Never>? {
        get { resources.seekTask }
        set { resources.seekTask = newValue }
    }
    private var pumpTask: Task<Void, Never>? {
        get { resources.pumpTask }
        set { resources.pumpTask = newValue }
    }
    private var streamFileID: UUID?
    private var streamVaultDirectory: URL?
    private var streamGeneration: UInt64 = 0
    private weak var streamSession: VaultSession?
    private var opening = false
    private var memoryLimited = false
    private var baseFrame: Int64 = 0
    private var totalFrames: Int64 = 0
    private var inFlight = 0
    private var reachedEOF = false
    private var pumping = false

    var fileID: UUID?
    var playing = false
    var progress = 0.0
    var failedFileID: UUID?

    init() {
        let center = NotificationCenter.default
        resources.observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                      object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleMemoryWarning() }
        })
        resources.observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                                      object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.memoryLimited = false
                self?.applyCacheBudget()
            }
        })
        resources.observers.append(center.addObserver(forName: .NSProcessInfoPowerStateDidChange,
                                                      object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applyCacheBudget() }
        })
        resources.observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                                      object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applyCacheBudget() }
        })
        resources.observers.append(center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                                                      object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.stop() }
        })
        // Audio notifications can arrive on an engine queue. Never tear down
        // an engine inline, or automatically resume a private recording.
        resources.observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                                      object: nil, queue: nil) { [weak self] note in
            guard let reason = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  reason == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor [weak self] in self?.interruptPlayback() }
        })
        resources.observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                      object: nil, queue: nil) { [weak self] note in
            guard let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor [weak self] in self?.interruptPlayback() }
        })
        resources.observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                      object: nil, queue: nil) { [weak self] note in
            guard let engine = note.object as? AVAudioEngine else { return }
            let id = ObjectIdentifier(engine)
            Task { @MainActor [weak self] in
                guard let self, let current = self.currentEngine, ObjectIdentifier(current) == id else { return }
                self.interruptPlayback()
            }
        })
    }

    var cachedBufferBytes: Int { stream?.cachedBytes ?? 0 }
    var canPause: Bool { playing || opening }

    private var desiredChunkLimit: Int {
        let info = ProcessInfo.processInfo
        return (memoryLimited || info.isLowPowerModeEnabled || info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue) ? 1 : 3
    }

    private func handleMemoryWarning() {
        memoryLimited = true
        if playing || opening {
            applyCacheBudget()
        } else {
            resources.stopOutput()
            releaseStream()
        }
    }

    private func applyCacheBudget() {
        stream?.setCacheLimit(desiredChunkLimit)
    }

    func toggle(_ file: MediaFile, in vault: MediaVault, fraction: Double) async throws {
        if canPause && fileID == file.id {
            pause()
            return
        }
        let reuse = !opening && stream != nil && streamFileID == file.id &&
            streamVaultDirectory == vault.directory && streamSession === vault.session
        if !reuse { stop() }
        pauseRetention?.cancel()
        pauseRetention = nil
        failedFileID = nil
        streamGeneration &+= 1
        let gen = streamGeneration
        let targetFraction = min(1, max(0, fraction >= 1 ? 0 : fraction))
        opening = true
        fileID = file.id
        progress = targetFraction
        do {
            try Task.checkCancellation()
            _ = try vault.session.read()
            let decoder: AudioStreamDecoder
            if let existing = stream {
                decoder = existing
            } else {
                let limit = desiredChunkLimit
                decoder = try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            continuation.resume(returning: try AudioStreamDecoder(file: file, in: vault, maxCachedChunks: limit))
                        } catch { continuation.resume(throwing: error) }
                    }
                }
                guard gen == streamGeneration else {
                    decoder.close()
                    throw CancellationError()
                }
                stream = decoder
                streamFileID = file.id
                streamVaultDirectory = vault.directory
                streamSession = vault.session
            }
            decoder.setCacheLimit(desiredChunkLimit)
            totalFrames = decoder.totalFrames
            // A drag can finish while the decoder opens or primes. Keep
            // the decoder and schedule only the last requested position.
            var startFrame: Int64
            var initialBuffers: (buffers: [AVAudioPCMBuffer], eof: Bool)
            repeat {
                try Task.checkCancellation()
                startFrame = Int64((progress * Double(totalFrames)).rounded())
                initialBuffers = try await decoder.prime(at: startFrame)
                try await resumeOutput(generation: gen)
                guard gen == streamGeneration else { throw CancellationError() }
                try Task.checkCancellation()
            } while startFrame != Int64((progress * Double(totalFrames)).rounded())
            _ = try vault.session.read()
            opening = false
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            ensureEngine(format: decoder.clientFormat)
            baseFrame = startFrame
            progress = totalFrames > 0 ? Double(startFrame) / Double(totalFrames) : targetFraction
            inFlight = 0
            reachedEOF = initialBuffers.eof
            for buf in initialBuffers.buffers {
                schedule(buf, generation: gen)
            }
            if initialBuffers.buffers.isEmpty {
                stop()
                return
            }
            try playOutput()
            playing = true
        } catch {
            guard gen == streamGeneration else { throw CancellationError() }
            stop()
            throw error
        }
    }

    func seek(to fraction: Double) {
        let clamped = min(1, max(0, fraction))
        progress = clamped
        guard !opening, totalFrames > 0 else { return }
        baseFrame = Int64((clamped * Double(totalFrames)).rounded())
        guard playing, let decoder = stream else { return }

        seekTask?.cancel()
        pumpTask?.cancel()
        pumping = false
        streamGeneration &+= 1
        let gen = streamGeneration
        resources.silence(suspending: false)
        inFlight = 0
        reachedEOF = false
        let target = baseFrame
        seekTask = Task { [weak self, decoder] in
            do {
                try Task.checkCancellation()
                let initial = try await decoder.prime(at: target)
                guard !Task.isCancelled, let self, gen == self.streamGeneration, self.playing else { return }
                try await self.resumeOutput(generation: gen)
                guard gen == self.streamGeneration, self.playing else { return }
                guard let session = self.streamSession else { throw JournalFailure.busy }
                _ = try session.read()
                self.reachedEOF = initial.eof
                for buf in initial.buffers { self.schedule(buf, generation: gen) }
                if initial.buffers.isEmpty {
                    self.stop()
                } else {
                    try self.playOutput()
                }
            } catch {
                guard let self, gen == self.streamGeneration else { return }
                self.reportFailure()
            }
        }
    }

    var currentEngine: AVAudioEngine? { (resources.output ?? resources.paused)?.engine }

    private func interruptPlayback() {
        if opening {
            let id = fileID, position = progress
            stop()
            fileID = id
            progress = position
            return
        }
        if playing { pause() }
        // A route change invalidates the previous engine's sample rate and
        // channel layout. Keep the decoder, rebuild the output on explicit play.
        resources.stopOutput()
    }

    func followPlayback() async {
        while playing, !Task.isCancelled {
            // During a seek the player is intentionally silent while priming.
            if let output = resources.output, !output.engine.isRunning {
                interruptPlayback()
                break
            }
            updateProgressFromNode()
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    // Retain the opened stream briefly on pause so dragging and resuming avoid reopening or re-reading.
    func pause() {
        if opening { stop(); return }
        guard playing else { return }
        updateProgressFromNode()
        seekTask?.cancel()
        seekTask = nil
        pumpTask?.cancel()
        pumpTask = nil
        pumping = false
        streamGeneration &+= 1
        resources.silence()
        inFlight = 0
        playing = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        schedulePauseRetention()
    }

    private func reportFailure() {
        let id = fileID
        stop()
        failedFileID = id
    }

    func stop() {
        let wasActive = playing || resources.output != nil || resources.paused != nil
        opening = false
        failedFileID = nil
        streamGeneration &+= 1
        pauseRetention?.cancel()
        pauseRetention = nil
        seekTask?.cancel()
        seekTask = nil
        pumpTask?.cancel()
        pumpTask = nil
        resources.stopOutput()
        releaseStream()
        playing = false
        progress = 0
        baseFrame = 0
        totalFrames = 0
        inFlight = 0
        reachedEOF = false
        pumping = false
        fileID = nil
        if wasActive { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    private func updateProgressFromNode() {
        guard playing, totalFrames > 0,
              let node = player,
              let nodeTime = node.lastRenderTime,
              let playerTime = node.playerTime(forNodeTime: nodeTime) else { return }
        let current = baseFrame + max(0, playerTime.sampleTime)
        progress = min(1, max(0, Double(current) / Double(totalFrames)))
    }

    private func resumeOutput(generation: UInt64) async throws {
        guard let paused = resources.paused else { return }
        await paused.drained()
        try Task.checkCancellation()
        guard generation == streamGeneration, resources.paused === paused else { throw CancellationError() }
        resources.paused = nil
        resources.output = paused
    }

    private func ensureEngine(format: AVAudioFormat) {
        if player?.outputFormat(forBus: 0) == format { return }
        resources.stopOutput()
        resources.output = PlaybackOutput(format: format)
    }

    private func playOutput() throws {
        guard let output = resources.output else { throw JournalFailure.busy }
        if !output.engine.isRunning { try output.engine.start() }
        output.player.play()
    }

    private func releaseStream() {
        stream?.close()
        stream = nil
        streamFileID = nil
        streamVaultDirectory = nil
        streamSession = nil
    }

    private func schedulePauseRetention() {
        pauseRetention?.cancel()
        pauseRetention = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard let self, !self.playing else { return }
            self.resources.stopOutput()
            self.releaseStream()
        }
    }

    private func schedule(_ buffer: AVAudioPCMBuffer, generation: UInt64) {
        guard let player else { return }
        inFlight += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.bufferPlayed(generation: generation)
            }
        }
    }

    private func bufferPlayed(generation: UInt64) {
        guard generation == streamGeneration, playing else { return }
        inFlight = max(0, inFlight - 1)
        if reachedEOF {
            if inFlight == 0 { stop() }
            return
        }
        pumpIfNeeded(generation: generation)
    }

    private func pumpIfNeeded(generation: UInt64) {
        guard !pumping, generation == streamGeneration, playing, !reachedEOF, inFlight < 3, let decoder = stream else { return }
        pumping = true
        pumpTask = Task { [weak self, decoder] in
            defer {
                if let self, generation == self.streamGeneration { self.pumping = false }
            }
            while let self, !Task.isCancelled, generation == self.streamGeneration, self.playing,
                  !self.reachedEOF, self.inFlight < 3 {
                do {
                    let next = try await decoder.nextBuffer()
                    guard !Task.isCancelled, generation == self.streamGeneration, self.playing else { return }
                    if let next {
                        self.schedule(next, generation: generation)
                    } else {
                        self.reachedEOF = true
                        if self.inFlight == 0 { self.stop() }
                        return
                    }
                } catch {
                    if generation == self.streamGeneration {
                        self.reportFailure()
                    }
                    return
                }
            }
        }
    }
}

struct AudioSeekBounds: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

// Decide the direction before recognition. Discarding vertical updates
// afterwards would still prevent the surrounding scroll view from moving.
private struct WaveformPan: UIGestureRecognizerRepresentable {
    @Binding var position: Double?
    let width: CGFloat
    let commit: (Double) -> Void

    final class Direction: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return false }
            let speed = pan.velocity(in: pan.view)
            return abs(speed.x) > abs(speed.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Direction { Direction() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let fraction = min(1, max(0, context.converter.localLocation.x / max(width, 1)))
        switch pan.state {
        case .began, .changed: position = fraction
        case .ended:
            position = nil
            commit(fraction)
        default: position = nil
        }
    }
}

struct DiaryAudioClip: View {
    let file: MediaFile
    let vault: MediaVault
    let deck: DiaryPlayback
    @State private var position = 0.0
    @State private var dragging: Double?
    @State private var failed = false

    private var active: Bool { deck.fileID == file.id }
    private var fraction: Double { dragging ?? (active ? deck.progress : position) }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    do { try await deck.toggle(file, in: vault, fraction: fraction) }
                    catch is CancellationError { }
                    catch { failed = true }
                }
            } label: {
                Image(systemName: active && deck.canPause ? "pause.fill" : "play.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(Color(uiColor: InkTone.gold.color))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(PaperTapStyle())
            .accessibilityLabel(active && deck.canPause ? "暂停" : "播放录音")
            .accessibilityIdentifier("audio.play")
            GeometryReader { frame in
                Waveform(levels: file.waveform, progress: fraction)
                    .frame(height: 30)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .preference(key: AudioSeekBounds.self, value: [frame.frame(in: .global)])
                    .gesture(WaveformPan(position: $dragging, width: frame.size.width, commit: seek))
            }
            .frame(height: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("播放进度")
            .accessibilityIdentifier("audio.seek")
            .accessibilityValue(audioTime(file.duration * fraction) + " / " + audioTime(file.duration))
            .accessibilityAdjustableAction { direction in
                seek(fraction + (direction == .increment ? 0.1 : -0.1))
            }
            Text(audioTime(fraction > 0 ? file.duration * fraction : file.duration))
                .font(.system(size: 12, design: .serif))
                .monospacedDigit()
                .foregroundStyle(.primary.opacity(0.65))
        }
        .onChange(of: active) { _, isActive in if !isActive { position = 0 } }
        .onChange(of: deck.failedFileID) { _, id in
            if id == file.id {
                failed = true
                deck.failedFileID = nil
            }
        }
        .alert("录音暂时无法播放", isPresented: $failed) { Button("好") {} }
    }

    private func seek(_ value: Double) {
        position = min(1, max(0, value))
        if active { deck.seek(to: position) }
    }
}

/// Decimate peaks as a recording grows, keeping the waveform bounded even on a long entry.
struct LevelEnvelope {
    private var step = 1
    private var samples = 0
    private var maximum: Float = 0
    private(set) var peaks: [Float] = []

    mutating func add(decibels: Float) {
        maximum = max(maximum, min(1, max(0, (decibels + 56) / 51)))
        samples += 1
        if samples >= step {
            peaks.append(maximum)
            maximum = 0
            samples = 0
        }
        if peaks.count == 192 {
            peaks = stride(from: 0, to: peaks.count, by: 2).map { max(peaks[$0], peaks[$0 + 1]) }
            step *= 2
        }
    }
}

struct RecordSheet: View {
    let book: Notebook
    let ticket: UUID
    let anchor: InsertionPoint
    let inserted: (UUID) -> Void
    private var vault: MediaVault { book.store.media }
    @State private var clip: Notebook.Recording?
    @State private var saving = false
    @State private var retryOnReturn = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(PrivacyLock.self) private var lock: PrivacyLock?
    @State private var recorder: AVAudioRecorder?
    @State private var start: Date?
    @State private var source: RecordingDraft?
    @State private var levels = LevelEnvelope()
    @State private var elapsed: TimeInterval = 0
    @State private var recording = false
    @State private var pendingStart = false
    private static let permissionNotice = "请在系统设置中允许访问麦克风。"
    @State private var message: String? = AVAudioApplication.shared.recordPermission == .denied ? permissionNotice : nil

    private var active: Bool { phase == .active && lock?.covered != true }

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Button {
                    finish(discard: true)
                    dismiss()
                } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel("取消录音")
                .accessibilityIdentifier("record.cancel")
                Spacer()
                Text(audioTime(elapsed))
                    .font(.custom("Georgia", size: 25))
                    .monospacedDigit()
                Spacer()
                Button { finish() } label: {
                    Image(systemName: "checkmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel("插入录音")
                .accessibilityIdentifier("record.save")
                .disabled(elapsed < 0.1)
            }
            VStack(spacing: 18) {
                if let message {
                    Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                } else {
                    Waveform(levels: levels.peaks, progress: 1).frame(height: 48)
                    Button {
                        if recording { pause() }
                        else { resume() }
                    } label: {
                        Image(systemName: recording ? "pause.fill" : "mic.fill")
                            .frame(width: 50, height: 50)
                            .glassEffect(.regular.interactive(), in: Circle())
                    }
                    .accessibilityLabel(recording ? "暂停录音" : "继续录音")
                    .accessibilityIdentifier("record.pause")
                    .disabled(recorder == nil)
                }
            }
            // Keep the timer and actions at the same height after a denial.
            .frame(minHeight: 48 + 18 + 50)
            .animation(.easeOut(duration: 0.14), value: message != nil)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 28)
        .presentationDetents([.height(246)])
        .interactiveDismissDisabled(start != nil)
        .disabled(saving)
        .task {
            guard message == nil else { return }
            let granted = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled else { return }
            guard granted else {
                message = Self.permissionNotice
                return
            }
            pendingStart = true
        }
        .task(id: recording) {
            guard recording, let recorder else { return }
            while !Task.isCancelled && recording {
                guard recorder.isRecording else { pause(); return }
                recorder.updateMeters()
                levels.add(decibels: recorder.peakPower(forChannel: 0))
                elapsed = recorder.currentTime
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .onChange(of: active && pendingStart) { _, ready in if ready { resume() } }
        .onChange(of: active) { _, available in
            if !available && recording { pause() }
            if available && retryOnReturn { finish() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            // Either the scene or the privacy gate may have gone first.
            finish()
        }
        .onChange(of: phase) { _, value in if value == .background { finish() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            finish()
        }
        .onDisappear { finish() }
    }

    private func resume() {
        pendingStart = false
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: .defaultToSpeaker)
            try session.setActive(true)
            if recorder == nil {
                guard let visit = book.session, visit.id == ticket else { throw JournalFailure.busy }
                let draft = try RecordingDraft(store: book.store, day: visit.day)
                source = draft
                let destination = draft.input
                let audio = try AVAudioRecorder(url: destination, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44100,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 96000
                ])
                guard audio.prepareToRecord() else { throw CocoaError(.fileWriteUnknown) }
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                                       ofItemAtPath: destination.path)
                audio.isMeteringEnabled = true
                recorder = audio
            }
            guard recorder?.record() == true else { throw CocoaError(.fileWriteUnknown) }
            if start == nil, let time = source?.began {
                start = time
                book.markStart(anchor.passageID, at: time)
            }
            recording = true
        } catch {
            pause()
            message = "麦克风暂时不可用，请稍后再试。"
        }
    }

    private func pause() {
        if let recorder { elapsed = max(elapsed, recorder.currentTime) }
        recorder?.pause()
        recording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // Register the write before returning from the notification even if
    // this sheet is about to disappear. Only the recorder stops here.
    private func finish(discard: Bool = false) {
        guard let source, !saving else { return }
        if recording { pause() }
        recorder?.stop()
        recorder = nil
        guard !discard, start != nil, elapsed >= 0.1 else {
            self.source = nil
            if let clip { book.discardRecording(clip) }
            else { source.discard() }
            if !discard { dismiss() }
            return
        }
        let draft = clip ?? Notebook.Recording(source: source,
            file: source.file(duration: elapsed, waveform: levels.peaks), anchor: anchor, ticket: ticket)
        clip = draft
        retryOnReturn = false
        do {
            let task = try book.saveRecording(draft)
            saving = true
            Task {
                do {
                    let tail = try await task.value
                    self.source = nil
                    inserted(tail)
                    dismiss()
                } catch {
                    saving = false
                    if !active || vault.session.locked { retryOnReturn = true }
                    else { message = "保存未完成，请重新点按完成。" }
                }
            }
        } catch {
            message = "保存未完成，请重新点按完成。"
        }
    }
}
