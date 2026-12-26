import CoreMedia

/// Formatting and frame arithmetic for media times.
enum Timecode {
    /// Tolerance (in frames) when snapping a time to the frame grid; absorbs CMTime/Double rounding.
    private static let frameEpsilon = 1e-3

    /// `seconds` as a CMTime, rounded (not truncated) to a fine timescale.
    static func time(seconds: Double) -> CMTime {
        CMTime(value: CMTimeValue((seconds * 600_000).rounded()), timescale: 600_000)
    }

    /// `HH:MM:SS:FF` at the given (rounded) frame rate.
    static func string(for time: CMTime, fps: Double) -> String {
        guard time.isValid, time.isNumeric else { return "--:--:--:--" }
        let rate = max(1, Int(fps.rounded()))
        // Small epsilon so e.g. 1.0 s at 30 fps doesn't land on frame 29 due to float error.
        let totalFrames = Int((max(0, time.seconds) * Double(rate) + frameEpsilon).rounded(.down))
        let frames = totalFrames % rate
        let totalSeconds = totalFrames / rate
        return String(format: "%02d:%02d:%02d:%02d",
                      totalSeconds / 3600, (totalSeconds / 60) % 60, totalSeconds % 60, frames)
    }

    /// Compact label for the ruler: `m:ss`, `h:mm:ss`, or `m:ss.f` when sub-second precision is needed.
    static func rulerLabel(seconds: Double, showTenths: Bool) -> String {
        let s = max(0, seconds)
        let whole = Int((s + 1e-6).rounded(.down))
        let h = whole / 3600, m = (whole / 60) % 60, sec = whole % 60
        var label = h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
        if showTenths {
            let tenths = Int(((s - Double(whole)) * 10 + 1e-6).rounded(.down))
            label += ".\(tenths)"
        }
        return label
    }

    /// Exact duration of one frame; NTSC rates (23.976, 29.97, 59.94) use their 1001-based form.
    static func frameDuration(fps: Double) -> CMTime {
        let rate = fps > 0 ? fps : 30
        let ntscBase = (rate * 1.001).rounded()
        if rate != rate.rounded(), abs(rate * 1.001 - ntscBase) < 0.01 {
            return CMTime(value: 1001, timescale: CMTimeScale(ntscBase * 1000))
        }
        if rate == rate.rounded() {
            return CMTime(value: 1, timescale: CMTimeScale(rate))
        }
        return Self.time(seconds: 1 / rate)
    }

    /// `time` moved by `frames` frames (negative = backwards), clamped to `0...duration`.
    static func step(_ time: CMTime, frames: Int, fps: Double, duration: CMTime) -> CMTime {
        let rate = fps > 0 ? fps : 30
        // Snap to the frame grid first, so stepping is stable regardless of where we are within a frame.
        let currentFrame = (time.seconds * rate + frameEpsilon).rounded(.down)
        let target = Self.time(seconds: (currentFrame + Double(frames)) / rate)
        return clamp(target, to: duration)
    }

    static func clamp(_ time: CMTime, to duration: CMTime) -> CMTime {
        if time < .zero { return .zero }
        if duration.isNumeric, time > duration { return duration }
        return time
    }
}
