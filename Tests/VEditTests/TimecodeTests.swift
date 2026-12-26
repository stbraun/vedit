import CoreMedia
import Testing
@testable import VEdit

struct TimecodeTests {
    private func t(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

    @Test func formatsZero() {
        #expect(Timecode.string(for: .zero, fps: 30) == "00:00:00:00")
    }

    @Test func formatsWholeSecondsWithoutFloatDrift() {
        #expect(Timecode.string(for: t(1), fps: 30) == "00:00:01:00")
        #expect(Timecode.string(for: CMTime(value: 1001 * 30, timescale: 30000), fps: 29.97) == "00:00:01:00")
    }

    @Test func formatsHoursMinutesFrames() {
        #expect(Timecode.string(for: t(3723.5), fps: 25) == "01:02:03:12")
    }

    @Test func invalidTime() {
        #expect(Timecode.string(for: .invalid, fps: 30) == "--:--:--:--")
    }

    @Test func rulerLabels() {
        #expect(Timecode.rulerLabel(seconds: 0, showTenths: false) == "0:00")
        #expect(Timecode.rulerLabel(seconds: 75, showTenths: false) == "1:15")
        #expect(Timecode.rulerLabel(seconds: 3661, showTenths: false) == "1:01:01")
        #expect(Timecode.rulerLabel(seconds: 2.5, showTenths: true) == "0:02.5")
    }

    @Test func stepsOneFrame() {
        let next = Timecode.step(t(1), frames: 1, fps: 30, duration: t(10))
        #expect(Timecode.string(for: next, fps: 30) == "00:00:01:01")
        let prev = Timecode.step(t(1), frames: -1, fps: 30, duration: t(10))
        #expect(Timecode.string(for: prev, fps: 30) == "00:00:00:29")
    }

    /// Regression: 226/30 s used to be truncated just below the frame boundary.
    @Test func repeatedStepsStayOnFrameGrid() {
        var time = Timecode.time(seconds: 7.5)
        time = Timecode.step(time, frames: 1, fps: 30, duration: t(10))
        #expect(Timecode.string(for: time, fps: 30) == "00:00:07:16")
        time = Timecode.step(time, frames: -2, fps: 30, duration: t(10))
        #expect(Timecode.string(for: time, fps: 30) == "00:00:07:14")
        for _ in 0..<45 { time = Timecode.step(time, frames: 1, fps: 30, duration: t(10)) }
        #expect(Timecode.string(for: time, fps: 30) == "00:00:08:29")
    }

    @Test func stepClampsToBounds() {
        #expect(Timecode.step(.zero, frames: -1, fps: 30, duration: t(10)) == .zero)
        #expect(Timecode.step(t(10), frames: 5, fps: 30, duration: t(10)) == t(10))
    }
}
