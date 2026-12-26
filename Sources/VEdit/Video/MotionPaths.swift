import CoreGraphics
import CoreImage
import Foundation

/// Evenly spaced samples of a value over time (media seconds), linearly interpolated.
struct SampledPath: Hashable, Sendable, Codable {
    /// Time of the first sample, in seconds of the original media.
    var start: Double
    /// Seconds between samples.
    var interval: Double
    var values: [Float]

    var end: Double { start + interval * Double(max(values.count - 1, 0)) }

    /// The value at `time`, held at the first or last sample outside the path.
    func value(at time: Double) -> Double {
        guard let first = values.first else { return 0 }
        guard values.count > 1, interval > 0 else { return Double(first) }
        let position = (time - start) / interval
        if position <= 0 { return Double(first) }
        let last = values.count - 1
        if position >= Double(last) { return Double(values[last]) }
        let index = Int(position)
        let t = Float(position - Double(index))
        return Double(values[index] + (values[index + 1] - values[index]) * t)
    }
}

// MARK: Stabilization

/// Takes the shake out of a handheld shot. The camera's movement is measured once
/// (`MotionAnalysis.measureCameraPath`) as the picture content's position in every frame; playback
/// moves each frame by the difference to a smoothed path and zooms in just enough to hide the
/// edges.
struct Stabilization: Hashable, Sendable, Codable {
    /// 0...1: how much of the movement is smoothed away (1 nearly locks the camera).
    var strength = 0.6
    /// Content position as fractions of the frame width and height (Core Image axes, y up).
    var x: SampledPath
    var y: SampledPath
    /// Zoom that hides the edges for the current strength (see `updateZoom()`).
    private(set) var zoom = 1.0

    static let maxZoom = 1.3

    init(strength: Double = 0.6, x: SampledPath, y: SampledPath) {
        self.strength = strength
        self.x = x
        self.y = y
        updateZoom()
    }

    /// Smoothing window (Gaussian sigma) in seconds.
    var sigma: Double { 0.08 + 2.0 * pow(min(max(strength, 0), 1), 2) }

    /// The shift that moves the frame at `time` onto the smoothed path (fractions of the frame).
    func correction(at time: Double) -> CGVector {
        CGVector(dx: Self.smoothed(x, at: time, sigma: sigma) - x.value(at: time),
                 dy: Self.smoothed(y, at: time, sigma: sigma) - y.value(at: time))
    }

    /// Recomputes `zoom` from the largest correction (call after changing `strength`).
    mutating func updateZoom() {
        var largest = 0.0
        let count = max(x.values.count, 1)
        for index in stride(from: 0, to: count, by: max(1, count / 400)) {
            let time = x.start + Double(index) * x.interval
            let shift = correction(at: time)
            largest = max(largest, abs(shift.dx), abs(shift.dy))
        }
        zoom = min(1 + 2 * largest, Self.maxZoom)
    }

    /// The path's Gaussian average around `time`.
    static func smoothed(_ path: SampledPath, at time: Double, sigma: Double) -> Double {
        guard path.values.count > 1, path.interval > 0 else { return path.value(at: time) }
        let radius = Int((3 * sigma / path.interval).rounded(.up))
        let center = Int(((time - path.start) / path.interval).rounded())
        var sum = 0.0, weights = 0.0
        for index in (center - radius)...(center + radius) {
            let clamped = min(max(index, 0), path.values.count - 1)
            let t = Double(index - center) * path.interval
            let weight = exp(-t * t / (2 * sigma * sigma))
            sum += Double(path.values[clamped]) * weight
            weights += weight
        }
        return weights > 0 ? sum / weights : path.value(at: time)
    }
}

// MARK: Tracking

/// A rectangle followed through the picture (`MotionAnalysis.track`): fractions of the frame,
/// origin top left, sampled over time.
struct TrackPath: Hashable, Sendable, Codable {
    var x: SampledPath
    var y: SampledPath
    var width: SampledPath
    var height: SampledPath

    /// The tracked rectangle at `time` (fractions, origin top left).
    func rect(at time: Double) -> CGRect {
        CGRect(x: x.value(at: time), y: y.value(at: time), width: width.value(at: time), height: height.value(at: time))
    }

    func center(at time: Double) -> CGPoint {
        let rect = rect(at: time)
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    var start: Double { x.start }
    var end: Double { x.end }
}

/// Moves an overlay or title along with a tracked subject: the centre is shifted by how far the
/// subject moved since the tracking started. Times are seconds from the item's start.
struct FollowPath: Hashable, Sendable, Codable {
    var track: TrackPath

    /// Shift of the centre at `time` (fractions of the output, origin top left).
    func offset(at time: Double) -> CGVector {
        let origin = track.center(at: track.start), now = track.center(at: time)
        return CGVector(dx: now.x - origin.x, dy: now.y - origin.y)
    }
}

extension FrameRenderer {
    /// Moves the frame onto the smoothed camera path and zooms in to hide the edges that come
    /// into view. `time` is the media time.
    static func stabilize(_ image: CIImage, _ stabilization: Stabilization, time: Double) -> CIImage {
        let extent = image.extent
        let shift = stabilization.correction(at: time)
        let zoom = stabilization.zoom
        let limit = (zoom - 1) / 2
        let dx = min(max(shift.dx, -limit), limit) * extent.width
        let dy = min(max(shift.dy, -limit), limit) * extent.height
        let center = CGPoint(x: extent.midX, y: extent.midY)
        let transform = CGAffineTransform(translationX: -center.x, y: -center.y)
            .concatenating(CGAffineTransform(scaleX: zoom, y: zoom))
            .concatenating(CGAffineTransform(translationX: center.x + dx * zoom, y: center.y + dy * zoom))
        return image.clampedToExtent().transformed(by: transform).cropped(to: extent)
    }
}
