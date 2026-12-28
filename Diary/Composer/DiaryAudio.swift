import AudioToolbox
import AVFAudio
import DiaryDomain
import SwiftUI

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
                deck.request(file, in: vault, fraction: fraction)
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
    @State private var microphone: DiaryPlayback.Recording?
    @State private var pendingStart: UUID?
    private static let permissionNotice = "请在系统设置中允许访问麦克风。"
    @State private var message: String? = AVAudioApplication.shared.recordPermission == .denied ? permissionNotice : nil

    private var recording: Bool { microphone != nil }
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
                        else if let access = vault.session.openID { resume(access) }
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
            guard message == nil, let access = vault.session.openID else { return }
            let granted = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled else { return }
            guard granted else {
                message = Self.permissionNotice
                return
            }
            pendingStart = access
        }
        .task(id: recording) {
            guard recording, let recorder else { return }
            while !Task.isCancelled && recording {
                guard recorder.isRecording, microphone?.access == vault.session.openID,
                      book.session?.id == ticket else { pause(); return }
                recorder.updateMeters()
                levels.add(decibels: recorder.peakPower(forChannel: 0))
                elapsed = recorder.currentTime
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .onChange(of: active && pendingStart != nil) { _, ready in
            if ready, let pendingStart { resume(pendingStart) }
        }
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

    private func resume(_ access: UUID) {
        guard active, !recording else { return }
        pendingStart = nil
        do {
            guard let visit = book.session, visit.id == ticket,
                  let owner = DiaryPlayback.Recording(in: vault, access: access) else { throw JournalFailure.busy }
            microphone = owner
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: .defaultToSpeaker)
            try session.setActive(true)
            if recorder == nil {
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
        } catch {
            pause()
            message = "麦克风暂时不可用，请稍后再试。"
        }
    }

    private func pause() {
        guard let microphone else { return }
        if let recorder { elapsed = max(elapsed, recorder.currentTime) }
        recorder?.pause()
        self.microphone = nil
        if microphone.end() {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // Register the write before returning from the notification even if
    // this sheet is about to disappear. Only the recorder stops here.
    private func finish(discard: Bool = false) {
        pendingStart = nil
        pause()
        guard let source, !saving else { return }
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
