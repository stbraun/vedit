import AVFoundation
import Observation

/// Owns the AVPlayer and publishes playback state for the UI.
@MainActor
@Observable
final class PlayerController {
    let player = AVPlayer()

    private(set) var currentTime: CMTime = .zero
    private(set) var duration: CMTime = .zero
    private(set) var isPlaying = false
    private(set) var frameRate: Double = 30
    private(set) var hasItem = false

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?

    init() {
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 60), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.currentTime = time
            }
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            let time = player.currentTime()
            Task { @MainActor in
                guard let self else { return }
                // AVPlayer re-reports `.paused` when a seek completes; only sync the time on a real
                // playing → paused transition, or a stale time would overwrite a newer seek target.
                if self.isPlaying, !playing { self.currentTime = time }
                self.isPlaying = playing
            }
        }
    }

    /// Plays `item` (a single asset now, a composition later). Starts paused at the first frame.
    func load(_ item: AVPlayerItem, duration: CMTime, frameRate: Double) {
        player.pause()
        player.replaceCurrentItem(with: item)
        self.duration = duration
        self.frameRate = frameRate
        currentTime = .zero
        hasItem = true
    }

    func load(_ clip: Clip) {
        load(AVPlayerItem(asset: clip.asset), duration: clip.duration, frameRate: clip.frameRate)
    }

    func togglePlayback() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard hasItem else { return }
        // Restart from the beginning when at (or within a frame of) the end.
        if duration.isNumeric, (duration - currentTime).seconds < 1 / frameRate {
            seek(to: .zero)
        }
        player.play()
    }

    func pause() {
        player.pause()
    }

    /// Frame-accurate seek; the UI updates immediately without waiting for the decoder.
    func seek(to time: CMTime) {
        guard hasItem else { return }
        let target = Timecode.clamp(time, to: duration)
        currentTime = target
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func seek(toSeconds seconds: Double) {
        seek(to: Timecode.time(seconds: seconds))
    }

    func step(frames: Int) {
        pause()
        seek(to: Timecode.step(currentTime, frames: frames, fps: frameRate, duration: duration))
    }

    func jump(seconds: Double) {
        seek(to: currentTime + Timecode.time(seconds: seconds))
    }

    func goToStart() { pause(); seek(to: .zero) }
    func goToEnd() { pause(); seek(to: duration) }
}
