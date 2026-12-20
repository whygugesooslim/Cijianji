import SwiftUI
import AVFoundation
import UIKit

/// A local, silent, pre-rendered background. The still is supplied by the
/// parent so a stopped player and an unready first frame never show black.
struct SceneLoop: UIViewRepresentable {
    let url: URL
    var active: Bool
    let mayStart: Bool
    // The two renders of the river share the same six-second motion.
    // Only overlap their decoders for the duration of the dissolve.
    @MainActor final class SharedPhase {
        weak var current: AVQueuePlayer?
    }
    let phase: SharedPhase?
    let settled: Bool
    func makeUIView(context: Context) -> ClipView { ClipView(url: url, phase: phase) }
    func updateUIView(_ view: ClipView, context: Context) {
        view.settled = settled
        view.playIfVisible(active, mayStart: mayStart)
    }
    static func dismantleUIView(_ view: ClipView, coordinator: ()) { view.releaseClip() }

    final class ClipView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        private var screen: AVPlayerLayer { layer as! AVPlayerLayer }
        private let url: URL
        private let phase: SharedPhase?
        private var player: AVQueuePlayer?
        private var loop: AVPlayerLooper?
        private var firstFrame: NSKeyValueObservation?
        private var active = false
        var settled = true

        init(url: URL, phase: SharedPhase?) {
            self.url = url
            self.phase = phase
            super.init(frame: .zero)
            isOpaque = false
            isUserInteractionEnabled = false
            backgroundColor = .clear
            screen.videoGravity = .resizeAspectFill
            screen.backgroundColor = UIColor.clear.cgColor
            screen.opacity = 0
        }
        // Decode only once a plate is on screen, while the fan is moving.
        private func makePlayer() -> AVQueuePlayer {
            let player = AVQueuePlayer()
            self.player = player
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            player.audiovisualBackgroundPlaybackPolicy = .pauses
            loop = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            firstFrame = screen.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, change in
                guard change.newValue == true else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.screen.isReadyForDisplay else { return }
                    self.firstFrame = nil
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.screen.opacity = 1
                    if self.active && !UIAccessibility.isReduceMotionEnabled {
                        // Composite over the matching full-size still from the first ready frame.
                        let blend = CABasicAnimation(keyPath: "opacity")
                        blend.fromValue = 0
                        blend.toValue = 1
                        blend.duration = 0.12
                        self.screen.add(blend, forKey: "firstFrame")
                    }
                    CATransaction.commit()
                }
            }
            screen.player = player
            return player
        }
        required init?(coder: NSCoder) { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            playIfVisible(active)
        }
        func playIfVisible(_ requested: Bool, mayStart: Bool = true) {
            // A clip that is already moving stays live on its way out.
            active = requested && (mayStart || player != nil)
            if active, window != nil {
                let player = self.player ?? makePlayer()
                if player.rate == 0 {
                    if let source = phase?.current, source !== player, source.rate != 0 {
                        let time = source.currentTime()
                        if time.isNumeric {
                            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
                        }
                    }
                    player.play()
                }
                // A second tap may reverse the dissolve. The last surface
                // left playing provides the timing reference for the next tap.
                if settled { phase?.current = player }
            } else {
                player?.pause()
            }
        }
        func releaseClip() {
            active = false
            firstFrame = nil
            player?.pause()
            loop?.disableLooping()
            loop = nil
            screen.player = nil
            player?.removeAllItems()
            player = nil
        }
    }
}
