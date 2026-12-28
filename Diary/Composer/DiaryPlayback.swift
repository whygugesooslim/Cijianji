import AudioToolbox
import AVFAudio
import Combine
import DiaryDomain
import Synchronization
import SwiftUI

func audioTime(_ seconds: TimeInterval) -> String {
    let value = Int(min(604_800, max(0, seconds)))
    return String(format: "%d:%02d", value / 60, value % 60)
}

struct Waveform: View {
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
                    ? Color(InkTone.gold.color) : Color.primary.opacity(0.42)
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
    @ObservationIgnored private var budgets: AnyCancellable?
    private var baseFrame: Int64 = 0
    private var totalFrames: Int64 = 0
    private var inFlight = 0
    private var reachedEOF = false
    private var pumping = false

    var fileID: UUID?
    var playing = false
    var progress = 0.0
    var failedFileID: UUID?

    // Claim playback before a task can yield to another window or another tap.
    private static weak var selected: DiaryPlayback?
    @ObservationIgnored private var pending: Task<Void, Never>?
    private var access: UUID?
    #if DEBUG && (os(macOS) || targetEnvironment(simulator))
    @ObservationIgnored var decodeOnly = false
    #endif

    static func stopCurrent() { selected?.stop() }

    #if os(iOS)
    @ObservationIgnored private var sessionActive = false

    // The microphone and all windows share one AVAudioSession. Only the
    // recording that claimed it may deactivate it on pause or failure.
    @MainActor final class Recording {
        fileprivate static weak var current: Recording?
        let access: UUID

        init?(in vault: MediaVault, access: UUID) {
            guard Self.current == nil, vault.session.openID == access else { return nil }
            self.access = access
            Self.current = self
            DiaryPlayback.stopCurrent()
        }

        func end() -> Bool {
            guard Self.current === self else { return false }
            Self.current = nil
            return true
        }
    }

    enum PageAction: Equatable {
        case keep, pause, stop

        @MainActor func apply(to deck: DiaryPlayback) {
            switch self {
            case .keep: break
            case .pause: deck.pause()
            case .stop: deck.stop()
            }
        }
    }

    func pageAction(_ passages: [Passage], in vault: MediaVault, hidden: Bool,
                    phase: ScenePhase, covered: Bool) -> PageAction {
        guard let fileID else { return .keep }
        guard !covered, phase != .background, let access, access == vault.session.openID else { return .stop }
        let present = passages.contains { passage in
            passage.blocks.contains { block in
                block.kind == .audio && block.assets.contains { $0.id == fileID }
            }
        }
        guard present else { return .stop }
        return hidden || phase != .active ? .pause : .keep
    }
    #endif

    @discardableResult
    func request(_ file: MediaFile, in vault: MediaVault, fraction: Double) -> Task<Void, Never>? {
        guard let gen = begin(file, in: vault, fraction: fraction) else { return nil }
        let task = Task { [weak self] in
            guard let self, gen == streamGeneration else { return }
            defer { if gen == self.streamGeneration { self.pending = nil } }
            do { try await open(file, in: vault, generation: gen) }
            catch is CancellationError { }
            catch { failedFileID = file.id }
        }
        pending = task
        return task
    }

    init() {
        let center = NotificationCenter.default
        budgets = ResourceLimits.shared.changes.sink { [weak self] state in
            guard let self else { return }
            if state.memoryPressure && !canPause {
                resources.stopOutput()
                releaseStream()
            } else {
                stream?.setCacheLimit(desiredChunkLimit)
            }
        }
        #if os(iOS)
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
        #endif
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

    private var desiredChunkLimit: Int { ResourceLimits.current.limited ? 1 : 3 }

    func toggle(_ file: MediaFile, in vault: MediaVault, fraction: Double) async throws {
        guard let gen = begin(file, in: vault, fraction: fraction) else { return }
        try await open(file, in: vault, generation: gen)
    }

    private func begin(_ file: MediaFile, in vault: MediaVault, fraction: Double) -> UInt64? {
        guard let permit = vault.session.openID else { stop(); return nil }
        #if os(iOS)
        guard Recording.current == nil else { return nil }
        #endif
        if Self.selected !== self { Self.stopCurrent() }
        if let access, permit != access { stop() }
        if canPause && fileID == file.id {
            pause()
            return nil
        }
        let reuse = !opening && stream != nil && streamFileID == file.id &&
            streamVaultDirectory == vault.directory && streamSession === vault.session
        if !reuse { stop() }
        Self.selected = self
        access = permit
        pauseRetention?.cancel()
        pauseRetention = nil
        failedFileID = nil
        streamGeneration &+= 1
        opening = true
        fileID = file.id
        progress = min(1, max(0, fraction >= 1 ? 0 : fraction))
        return streamGeneration
    }

    private func open(_ file: MediaFile, in vault: MediaVault, generation gen: UInt64) async throws {
        do {
            try Task.checkCancellation()
            guard let access, vault.session.openID == access else { throw CancellationError() }
            _ = try vault.session.read()
            let decoder: AudioStreamDecoder
            if let existing = stream {
                decoder = existing
            } else {
                let limit = desiredChunkLimit
                let source = try vault.borrowing(access)
                decoder = try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            continuation.resume(returning: try AudioStreamDecoder(file: file, in: source, maxCachedChunks: limit))
                        } catch { continuation.resume(throwing: error) }
                    }
                }
                guard gen == streamGeneration, !Task.isCancelled, !source.session.locked else {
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
            guard vault.session.openID == access else { throw CancellationError() }
            _ = try vault.session.read()
            opening = false
            #if DEBUG && (os(macOS) || targetEnvironment(simulator))
            if decodeOnly {
                // Exercise a real paused stream without creating an output or audio session.
                schedulePauseRetention()
                return
            }
            #endif
            try prepareSession()
            ensureEngine(format: decoder.clientFormat)
            baseFrame = startFrame
            if totalFrames > 0 { progress = Double(startFrame) / Double(totalFrames) }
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
            if access != vault.session.openID { stop(); throw CancellationError() }
            stop()
            throw error
        }
    }

    private func checkStreamAccess() -> Bool {
        guard let access, access == streamSession?.openID else { stop(); return false }
        return true
    }

    func seek(to fraction: Double) {
        guard stream == nil || checkStreamAccess() else { return }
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
                guard gen == self.streamGeneration, self.playing, self.checkStreamAccess() else { return }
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
            let id = fileID, position = progress, permit = access
            stop()
            access = permit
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
        while playing, !Task.isCancelled, checkStreamAccess() {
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
        endSession()
        schedulePauseRetention()
    }

    private func reportFailure() {
        guard checkStreamAccess() else { return }
        let id = fileID
        stop()
        failedFileID = id
    }

    func stop() {
        pending?.cancel()
        pending = nil
        access = nil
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
        endSession()
        if Self.selected === self { Self.selected = nil }
    }

    // The Mac output engine owns its route. Mobile playback also participates
    // in the device-wide audio session and yields it back to other apps.
    private func prepareSession() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
        sessionActive = true
        #endif
    }

    private func endSession() {
        #if os(iOS)
        guard Self.selected === self, sessionActive else { return }
        sessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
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
                    guard !Task.isCancelled, generation == self.streamGeneration, self.playing,
                          self.checkStreamAccess() else { return }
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
