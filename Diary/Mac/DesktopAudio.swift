import AVFAudio
import AudioToolbox
import SwiftUI

/// Starting a second clip, including in another window, silences the first.
@MainActor
private enum DesktopSound {
    private static weak var current: DiaryPlayback?

    static func owns(_ deck: DiaryPlayback) -> Bool { current === deck }

    static func select(_ deck: DiaryPlayback?) {
        if current !== deck { current?.stop() }
        current = deck
    }
}

struct DesktopAudioClip: View {
    let file: MediaFile
    let media: MediaVault

    @State private var deck: DiaryPlayback?
    @State private var source: MediaVault?
    @State private var pending: Task<Void, Never>?
    @State private var offset: Double = 0
    @State private var dragging: Double?
    @State private var failed = false
    @FocusState private var focused: Bool

    private var canPause: Bool { deck?.canPause == true }
    private var position: Double {
        if let dragging { return dragging }
        if let deck, deck.fileID == file.id { return deck.progress }
        return offset
    }

    var body: some View {
        HStack(spacing: 9) {
            Button(action: play) {
                Image(systemName: canPause ? "pause.fill" : "play.fill")
                    .foregroundStyle(WritingInk.gold)
                    .frame(width: 36, height: 36).contentShape(Circle())
            }
            .buttonStyle(DesktopMediaButton())
            .accessibilityLabel(canPause ? "暂停" : "播放录音")
            .accessibilityIdentifier("audio.play")
            GeometryReader { bounds in
                Waveform(levels: file.waveform, progress: position)
                    .frame(height: 27)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { dragging = min(1, max(0, $0.location.x / max(1, bounds.size.width))) }
                        .onEnded { event in
                            seek(event.location.x / max(1, bounds.size.width))
                            dragging = nil
                            focused = true
                        })
            }
            .frame(height: 36)
            .focusable()
            .focused($focused)
            .background { if focused { Capsule().fill(WritingInk.gold.opacity(0.08)) } }
            .onKeyPress(.leftArrow) { seek(position - 5 / max(1, file.duration)); return .handled }
            .onKeyPress(.rightArrow) { seek(position + 5 / max(1, file.duration)); return .handled }
            .onKeyPress(.space) { play(); return .handled }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("播放进度")
            .accessibilityIdentifier("audio.seek")
            .accessibilityValue(audioTime(file.duration * position) + " / " + audioTime(file.duration))
            .accessibilityAdjustableAction { seek(position + ($0 == .increment ? 0.1 : -0.1)) }
            Text(audioTime(position > 0 ? position * file.duration : file.duration))
                .monospacedDigit()
                .font(.system(size: 12, design: .serif))
                .foregroundStyle(WritingInk.moon.opacity(0.68))
        }
        .focusEffectDisabled()
        .task(id: deck?.playing) { if let deck, deck.playing { await deck.followPlayback() } }
        .onChange(of: deck?.fileID) { _, id in if id == nil { offset = 0; source = nil } }
        .onChange(of: deck?.failedFileID) { _, id in
            if id == file.id { failed = true; deck?.failedFileID = nil }
        }
        .alert("录音暂时无法播放", isPresented: $failed) { Button("好") {} }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in stop() }
        .onDisappear { stop() }
    }

    private func play() {
        guard let access = media.session.openID else { return }
        let player = deck ?? DiaryPlayback()
        deck = player
        DesktopSound.select(player)
        if player.canPause { player.pause(); return }
        if source?.session.locked != false { source = try? media.borrowing(access) }
        guard let source else { return }
        pending?.cancel()
        pending = Task {
            do {
                try Task.checkCancellation()
                guard access == media.session.openID, DesktopSound.owns(player) else { return }
                try await player.toggle(file, in: source, fraction: position)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled, access == media.session.openID { failed = true }
            }
        }
    }

    private func seek(_ value: Double) {
        offset = min(1, max(0, value))
        if let deck, deck.fileID == file.id { deck.seek(to: offset) }
    }

    private func stop() {
        pending?.cancel()
        pending = nil
        deck?.stop()
        deck = nil
        source = nil
        dragging = nil
        offset = 0
        failed = false
    }
}

struct DesktopAudio: View {
    let store: JournalStore
    let day: Day
    var active = true
    let insert: @MainActor (MediaFile, RecordingDraft) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var recorder = DesktopRecorder()
    @State private var startWhenReady = false
    private static weak var current: DesktopRecorder?

    // Only the library's writer can have an open recording. Join its one
    // publication before closing the write session or revoking its key.
    static func finish(in store: JournalStore?) async {
        guard let store, let current, current.owner === store else { return }
        current.close()
        await current.pending?.value
    }

    private var ready: Bool { active && phase == .active && !store.media.session.locked }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button { recorder.cancel(); dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 36, height: 36).contentShape(Circle())
                }
                .accessibilityLabel("取消录音")
                .accessibilityIdentifier("record.cancel")
                .keyboardShortcut(.cancelAction)
                Spacer()
                Text(audioTime(recorder.elapsed)).font(.custom("Georgia", size: 25)).monospacedDigit()
                Spacer()
                Button { recorder.finish() } label: {
                    Image(systemName: "checkmark").frame(width: 36, height: 36).contentShape(Circle())
                }
                .accessibilityLabel("插入录音")
                .accessibilityIdentifier("record.save")
                .keyboardShortcut(.defaultAction)
                .disabled(recorder.elapsed < 0.1)
            }
            Waveform(levels: recorder.levels.peaks, progress: 1).frame(height: 46)
            if let message = recorder.message {
                Text(message).font(.callout).multilineTextAlignment(.center)
                    .foregroundStyle(WritingInk.moon.opacity(0.85)).frame(height: 50)
            } else {
                Button {
                    if recorder.recording { recorder.pause() }
                    else { resume() }
                } label: {
                    Image(systemName: recorder.recording ? "pause.fill" : "mic.fill")
                        .frame(width: 50, height: 50).contentShape(Circle())
                        .modifier(WritingGlass(shape: Circle()))
                }
                .keyboardShortcut(.space, modifiers: [])
                .accessibilityLabel(recorder.recording ? "暂停录音" : "继续录音")
                .accessibilityIdentifier("record.pause")
                .disabled(!ready || !recorder.started)
            }
        }
        .frame(minWidth: 280, idealWidth: 380, maxWidth: 470)
        .padding(.horizontal, 26).padding(.top, 16).padding(.bottom, 26)
        .background(WritingInk.paper)
        .buttonStyle(DesktopMediaButton())
        .focusEffectDisabled()
        .tint(WritingInk.gold)
        .privacySensitive()
        .interactiveDismissDisabled(recorder.started)
        .disabled(recorder.saving || !active)
        .task {
            DesktopSound.select(nil)
            let granted = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled else { return }
            if granted { startWhenReady = true }
            else { recorder.message = "请在系统设置中允许访问麦克风。" }
        }
        .onChange(of: startWhenReady && ready) { _, value in
            if value { startWhenReady = false; resume() }
        }
        .task(id: recorder.recording) {
            while recorder.recording, !Task.isCancelled {
                recorder.sample()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .onChange(of: phase) { _, next in if next != .active { recorder.pause() } }
        .onChange(of: active) { _, enabled in if !enabled { recorder.close(); dismiss() } }
        .onChange(of: recorder.saved) { _, done in if done { dismiss() } }
        .onDisappear { recorder.close() }
    }

    private func resume() {
        Self.current = recorder
        recorder.resume(store, day: day, insert: insert)
    }
}

/// The draft owns a receipt before the microphone starts. A lock can revoke the
/// session mid-save. Finish sealing just this recording and leave its receipt
/// for the normal journal recovery path instead of attaching to a later editor.
@MainActor @Observable
private final class DesktopRecorder {
    @ObservationIgnored private(set) weak var owner: JournalStore?
    @ObservationIgnored private(set) var pending: Task<Void, Never>?
    @ObservationIgnored private var insert: (@MainActor (MediaFile, RecordingDraft) async throws -> Void)?
    private var draft: RecordingDraft?
    private var vault: MediaVault?
    private var input: AVAudioRecorder?
    private var file: MediaFile?
    private var published = false
    private var closed = false
    private(set) var recording = false
    private(set) var saving = false
    private(set) var saved = false
    private(set) var levels = LevelEnvelope()
    private(set) var elapsed: TimeInterval = 0
    var message: String?

    var started: Bool { draft != nil }

    func resume(_ store: JournalStore, day: Day,
                insert: @escaping @MainActor (MediaFile, RecordingDraft) async throws -> Void) {
        guard !closed, !recording, !saving, file == nil, let access = store.media.session.openID else { return }
        do {
            if input == nil {
                let media = try store.media.borrowing(access)
                owner = store
                self.insert = insert
                media.beginWriteActivity()
                vault = media
                let source = try RecordingDraft(store: store, day: day)
                draft = source
                let recorder = try AVAudioRecorder(url: source.input, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                    AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000
                ])
                input = recorder
                guard recorder.prepareToRecord() else { throw CocoaError(.fileWriteUnknown) }
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                                      ofItemAtPath: source.input.path)
                recorder.isMeteringEnabled = true
            }
            guard let input, vault?.session.locked == false, input.record() else { throw CocoaError(.fileWriteUnknown) }
            recording = true
        } catch {
            if elapsed == 0 { input?.stop(); draft?.discard(); release() }
            message = "麦克风暂时不可用，请稍后再试。"
        }
    }

    func sample() {
        guard recording, let input else { return }
        guard input.isRecording else { pause(); return }
        input.updateMeters()
        levels.add(decibels: input.peakPower(forChannel: 0))
        elapsed = max(elapsed, input.currentTime)
    }

    func pause() {
        guard recording, let input else { return }
        elapsed = max(elapsed, input.currentTime)
        input.pause()
        recording = false
    }

    func cancel() {
        guard !saving else { return }
        closed = true
        pause()
        input?.stop()
        if published, let file, let vault { try? vault.removeOriginal(at: vault.url(for: file)) }
        draft?.discard()
        release()
    }

    func close() {
        closed = true
        guard !saving, draft != nil else { return }
        if file == nil { finish() }
        else { release() }
    }

    func finish() {
        guard let draft, let vault, let insert, !saving else { return }
        pause()
        input?.stop()
        input = nil
        guard elapsed >= 0.1 else { draft.discard(); release(); return }
        let ready = file ?? draft.file(duration: elapsed, waveform: levels.peaks)
        file = ready
        saving = true
        pending = Task {
            defer { saving = false; pending = nil }
            do {
                if !published {
                    try await draft.commit(ready, to: vault)
                    published = true
                }
                guard !vault.session.locked else { release(); return }
                try await insert(ready, draft)
                release()
                saved = true
            } catch {
                if closed || vault.session.locked { release() }
                else { message = "保存未完成，请重新点按完成。" }
            }
        }
    }

    private func release() {
        vault?.endWriteActivity()
        vault = nil
        owner = nil
        insert = nil
        draft = nil
        input = nil
        file = nil
        levels = LevelEnvelope()
        elapsed = 0
        recording = false
    }
}
