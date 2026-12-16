import SwiftUI
import AVFAudio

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

/// Encrypted clips stay in memory as compressed audio until pause. No playback file on disk.
@MainActor @Observable
final class DiaryPlayback {
    private var player: AVAudioPlayer?
    var fileID: UUID?
    var playing = false
    var progress = 0.0

    func toggle(_ file: MediaFile, in vault: MediaVault, fraction: Double) throws {
        if playing && fileID == file.id {
            pause()
            return
        }
        stop()
        do {
            let session = AVAudioSession.sharedInstance()
            let loaded: AVAudioPlayer
            if try vault.session.read() == nil {
                loaded = try AVAudioPlayer(contentsOf: vault.url(for: file))
            } else {
                loaded = try AVAudioPlayer(data: vault.load(file))
            }
            player = loaded
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            progress = fraction >= 1 ? 0 : fraction
            loaded.currentTime = progress * loaded.duration
            guard loaded.play() else { throw CocoaError(.fileReadCorruptFile) }
            fileID = file.id
            playing = true
        } catch {
            stop()
            throw error
        }
    }

    func seek(to fraction: Double) {
        progress = fraction
        if let player { player.currentTime = fraction * player.duration }
    }

    func followPlayback() async {
        while playing, !Task.isCancelled, let player {
            guard player.isPlaying else { stop(); return }
            progress = player.currentTime / max(0.1, player.duration)
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // Resuming opens the file afresh. Keep the position, not the decoder or audio session.
    func pause() {
        guard let player else { return }
        if player.duration > 0 { progress = player.currentTime / player.duration }
        player.stop()
        self.player = nil
        playing = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func stop() {
        pause()
        progress = 0
        fileID = nil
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
                do { try deck.toggle(file, in: vault, fraction: fraction) }
                catch { failed = true }
            } label: {
                Image(systemName: active && deck.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(Color(uiColor: InkTone.gold.color))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(PaperTapStyle())
            .accessibilityLabel(active && deck.playing ? "暂停" : "播放录音")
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
    let vault: MediaVault
    let began: (Date) -> Void
    let insert: (MediaFile, Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(PrivacyLock.self) private var lock: PrivacyLock?
    @State private var recorder: AVAudioRecorder?
    @State private var start: Date?
    @State private var url: URL?
    @State private var levels = LevelEnvelope()
    @State private var elapsed: TimeInterval = 0
    @State private var recording = false
    @State private var pendingStart = false
    @State private var message: String?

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
        .buttonStyle(.plain)
        .padding(.horizontal, 28)
        .presentationDetents([.height(246)])
        .interactiveDismissDisabled(start != nil)
        .task {
            let granted = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled else { return }
            guard granted else {
                message = "请在系统设置中允许访问麦克风。"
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
        .onChange(of: active) { _, available in if !available && recording { pause() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            // Commit on UIKit's notification before a pending scene-phase draft save.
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
                let destination = try vault.temporaryURL(extension: "m4a")
                url = destination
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
            if start == nil {
                let time = Date()
                start = time
                began(time)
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

    // Commit in bounded chunks before the scene can be suspended.
    private func finish(discard: Bool = false) {
        guard let url else { return }
        if recording { pause() }
        recorder?.stop()
        recorder = nil
        if !discard, let start, elapsed >= 0.1 {
            let file = MediaFile(name: "录音.m4a", duration: elapsed, waveform: levels.peaks)
            do {
                try vault.commitTemporary(url, as: file)
                self.url = nil
                insert(file, start)
                dismiss()
            } catch {
                message = "保存未完成，请重新点按完成。"
            }
        } else {
            self.url = nil
            vault.discardTemporary(url)
            if !discard { dismiss() }
        }
    }
}
