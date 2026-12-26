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
    /// The J/K/L shuttle speed: negative plays backwards, 0 when stopped or playing normally (Space).
    private(set) var shuttleRate: Double = 0

    /// Shuttle speeds; each further press of J or L moves one step up.
    nonisolated static let shuttleSpeeds: [Double] = [1, 2, 4, 8]

    @ObservationIgnored private var reverseTask: Task<Void, Never>?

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
                if !playing, self.reverseTask == nil { self.shuttleRate = 0 }
            }
        }
    }

    /// Plays `item`, paused. With `keepPosition` the playhead stays where it was (clamped to the
    /// new duration), e.g. after reordering clips; otherwise it starts at the first frame.
    func load(_ item: AVPlayerItem, duration: CMTime, frameRate: Double, keepPosition: Bool = false) {
        let position = keepPosition ? Timecode.clamp(currentTime, to: duration) : .zero
        player.pause()
        player.replaceCurrentItem(with: item)
        self.duration = duration
        self.frameRate = frameRate
        hasItem = true
        currentTime = position
        if position != .zero {
            player.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func load(_ sequence: JoinedSequence, audioMix: AVAudioMix?, keepPosition: Bool) {
        load(sequence.makePlayerItem(audioMix: audioMix), duration: sequence.duration,
             frameRate: sequence.frameRate, keepPosition: keepPosition)
    }

    /// Applies new audio levels to the current item without interrupting playback.
    func setAudioMix(_ audioMix: AVAudioMix?) {
        player.currentItem?.audioMix = audioMix
    }

    /// Applies new picture settings to the current item; when paused, the shown frame is redrawn.
    func setVideoComposition(_ videoComposition: AVVideoComposition) {
        player.currentItem?.videoComposition = videoComposition
        if !isPlaying, hasItem {
            player.seek(to: currentTime, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func unload() {
        stopShuttle()
        player.pause()
        player.replaceCurrentItem(with: nil)
        duration = .zero
        currentTime = .zero
        hasItem = false
    }

    func togglePlayback() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard hasItem else { return }
        stopShuttle()
        // Restart from the beginning when at (or within a frame of) the end.
        if duration.isNumeric, (duration - currentTime).seconds < 1 / frameRate {
            seek(to: .zero)
        }
        player.play()
    }

    func pause() {
        stopShuttle()
        player.pause()
    }

    // MARK: Shuttle (J/K/L)

    /// L plays forwards and J backwards; pressing the same key again goes faster (1×, 2×, 4×, 8×),
    /// the other key slows down and then turns around.
    func shuttle(forward: Bool) {
        guard hasItem else { return }
        shuttle(to: Self.nextShuttleRate(from: shuttleRate, forward: forward))
    }

    /// The speed after pressing L (`forward`) or J at `rate`.
    nonisolated static func nextShuttleRate(from rate: Double, forward: Bool) -> Double {
        let direction: Double = forward ? 1 : -1
        let magnitude = abs(rate)
        if rate == 0 { return direction }
        if (rate > 0) == forward {
            let next = shuttleSpeeds.first { $0 > magnitude } ?? shuttleSpeeds.last!
            return direction * next
        }
        // Against the current direction: slow down one step, then stop and turn.
        guard let lower = shuttleSpeeds.last(where: { $0 < magnitude }) else { return 0 }
        return -direction * lower
    }

    /// K: stop the shuttle (and playback).
    func stopShuttling() {
        pause()
    }

    private func shuttle(to rate: Double) {
        reverseTask?.cancel()
        reverseTask = nil
        guard rate != 0 else {
            shuttleRate = 0
            player.pause()
            return
        }
        if rate > 0, duration.isNumeric, (duration - currentTime).seconds < 1 / frameRate { seek(to: .zero) }
        shuttleRate = rate
        if rate > 0 || player.currentItem?.canPlayReverse == true {
            if rate < 0, currentTime <= .zero { shuttleRate = 0; return }
            player.rate = Float(rate)
        } else {
            // The item can't play backwards: show frames stepping back at the shuttle speed.
            player.pause()
            reverseTask = Task { @MainActor [weak self] in
                let interval = 1.0 / 15
                while !Task.isCancelled {
                    guard let self else { return }
                    let target = self.currentTime - Timecode.time(seconds: interval * abs(rate))
                    if target <= .zero {
                        self.seek(to: .zero)
                        self.reverseTask = nil
                        self.shuttleRate = 0
                        return
                    }
                    self.currentTime = target
                    _ = await self.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                    try? await Task.sleep(for: .seconds(interval))
                }
            }
        }
    }

    private func stopShuttle() {
        reverseTask?.cancel()
        reverseTask = nil
        shuttleRate = 0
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
