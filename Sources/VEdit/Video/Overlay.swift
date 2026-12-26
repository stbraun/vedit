import CoreMedia
import Foundation

/// Where and how an overlay is drawn over the main picture.
struct OverlayLayout: Hashable, Sendable, Codable {
    /// Centre of the overlay as fractions of the output (0,0 = top left).
    var centerX = 0.5
    var centerY = 0.5
    /// Width as a fraction of the output width; the height follows the overlay's aspect ratio.
    var width = 0.3
    var opacity = 1.0
    /// Fade in / out in seconds.
    var fadeIn = 0.0
    var fadeOut = 0.0
    /// A thin white frame around the overlay (for picture-in-picture).
    var border = false
    /// Position, size and opacity at moments of the overlay (seconds from its start). With
    /// keyframes these values are animated between them; without, the fixed values above apply.
    var keyframes: [OverlayKeyframe]?
    /// Moves the overlay along with a subject tracked in the video (added in 0.4).
    var follow: FollowPath?

    static let widthRange: ClosedRange<Double> = 0.05...1
    /// Distance of the corner presets from the edges, as a fraction of the output height.
    static let margin = 0.04

    /// Ready-made placements.
    enum Preset: String, CaseIterable, Identifiable {
        case topLeft, topRight, bottomLeft, bottomRight, center, fullFrame
        var id: String { rawValue }
        var title: String {
            switch self {
            case .topLeft: "Top Left"
            case .topRight: "Top Right"
            case .bottomLeft: "Bottom Left"
            case .bottomRight: "Bottom Right"
            case .center: "Center"
            case .fullFrame: "Full Frame"
            }
        }
        var systemImage: String {
            switch self {
            case .topLeft: "arrow.up.left.square"
            case .topRight: "arrow.up.right.square"
            case .bottomLeft: "arrow.down.left.square"
            case .bottomRight: "arrow.down.right.square"
            case .center: "square.dashed"
            case .fullFrame: "rectangle.inset.filled"
            }
        }
    }

    /// Moves (and for full frame, sizes) the overlay to `preset`, for an overlay with aspect ratio
    /// `aspect` (width / height) in an output with aspect ratio `outputAspect`.
    mutating func apply(_ preset: Preset, aspect: Double, outputAspect: Double) {
        if preset == .fullFrame {
            width = 1
            centerX = 0.5
            centerY = 0.5
            return
        }
        // Size as fractions of the output.
        let w = width
        let h = width * outputAspect / max(aspect, 0.01)
        let marginX = Self.margin / outputAspect, marginY = Self.margin
        switch preset {
        case .topLeft: (centerX, centerY) = (marginX + w / 2, marginY + h / 2)
        case .topRight: (centerX, centerY) = (1 - marginX - w / 2, marginY + h / 2)
        case .bottomLeft: (centerX, centerY) = (marginX + w / 2, 1 - marginY - h / 2)
        case .bottomRight: (centerX, centerY) = (1 - marginX - w / 2, 1 - marginY - h / 2)
        case .center, .fullFrame: (centerX, centerY) = (0.5, 0.5)
        }
    }

    /// 0…1 opacity `time` seconds into an overlay of `duration`, keyframes and fades included.
    func opacity(at time: Double, duration: Double) -> Double {
        values(at: time).opacity * FrameRenderer.fadeLevel(at: time, duration: duration, fadeIn: fadeIn, fadeOut: fadeOut)
    }

    // MARK: Keyframes

    var isAnimated: Bool { !(keyframes ?? []).isEmpty }

    /// The fixed values as a keyframe at `time`.
    private func baseValues(at time: Double) -> OverlayKeyframe {
        OverlayKeyframe(time: time, centerX: centerX, centerY: centerY, width: width, opacity: opacity)
    }

    /// Position, size and opacity `time` seconds into the overlay: interpolated (eased) between
    /// the keyframes around it, held before the first and after the last.
    func values(at time: Double) -> OverlayKeyframe {
        guard let frames = keyframes, let first = frames.first, let last = frames.last else { return baseValues(at: time) }
        if time <= first.time { return first.at(time) }
        if time >= last.time { return last.at(time) }
        let index = frames.firstIndex { $0.time > time } ?? frames.count - 1
        let a = frames[index - 1], b = frames[index]
        var p = b.time > a.time ? (time - a.time) / (b.time - a.time) : 1
        p = p * p * (3 - 2 * p)
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * p }
        return OverlayKeyframe(time: time, centerX: mix(a.centerX, b.centerX), centerY: mix(a.centerY, b.centerY),
                               width: mix(a.width, b.width), opacity: mix(a.opacity, b.opacity))
    }

    /// The layout as it is `time` seconds into the overlay (keyframed values filled in).
    func resolved(at time: Double) -> OverlayLayout {
        var layout = self
        if isAnimated {
            let current = values(at: time)
            layout.centerX = current.centerX
            layout.centerY = current.centerY
            layout.width = current.width
            layout.opacity = current.opacity
        }
        if let follow {
            let offset = follow.offset(at: time)
            layout.centerX += offset.dx
            layout.centerY += offset.dy
        }
        return layout
    }

    /// The keyframe within `tolerance` seconds of `time`, if any.
    func keyframeIndex(near time: Double, tolerance: Double) -> Int? {
        guard let frames = keyframes else { return nil }
        return frames.indices.min { abs(frames[$0].time - time) < abs(frames[$1].time - time) }
            .flatMap { abs(frames[$0].time - time) <= tolerance ? $0 : nil }
    }

    /// Changes position, size or opacity as seen at `time`. Without keyframes the fixed values
    /// change; with keyframes the one at `time` does, and one is added there if there is none.
    mutating func update(at time: Double, tolerance: Double, _ change: (inout OverlayKeyframe) -> Void) {
        guard isAnimated else {
            var values = baseValues(at: time)
            change(&values)
            centerX = values.centerX
            centerY = values.centerY
            width = values.width
            opacity = values.opacity
            return
        }
        if let index = keyframeIndex(near: time, tolerance: tolerance) {
            change(&keyframes![index])
        } else {
            var frame = values(at: time)
            change(&frame)
            keyframes!.append(frame)
            keyframes!.sort { $0.time < $1.time }
        }
    }

    /// Adds a keyframe at `time` holding the values seen there (replacing one within `tolerance`).
    mutating func addKeyframe(at time: Double, tolerance: Double) {
        let frame = values(at: time)
        var frames = keyframes ?? []
        frames.removeAll { abs($0.time - time) <= tolerance }
        frames.append(frame)
        keyframes = frames.sorted { $0.time < $1.time }
    }

    /// Removes a keyframe; when the last one goes, its values become the fixed values.
    mutating func removeKeyframe(at index: Int) {
        guard var frames = keyframes, frames.indices.contains(index) else { return }
        let removed = frames.remove(at: index)
        if frames.isEmpty {
            centerX = removed.centerX
            centerY = removed.centerY
            width = removed.width
            opacity = removed.opacity
            keyframes = nil
        } else {
            keyframes = frames
        }
    }

    /// Removes all keyframes, keeping the values seen at `time`.
    mutating func removeAllKeyframes(keepingValuesAt time: Double) {
        let current = values(at: time)
        centerX = current.centerX
        centerY = current.centerY
        width = current.width
        opacity = current.opacity
        keyframes = nil
    }
}

/// An overlay's position, size and opacity at one moment (seconds from the overlay's start).
struct OverlayKeyframe: Hashable, Sendable, Codable {
    var time: Double
    var centerX: Double
    var centerY: Double
    var width: Double
    var opacity: Double

    func at(_ time: Double) -> OverlayKeyframe {
        var copy = self
        copy.time = time
        return copy
    }
}

/// A picture or video drawn over the main track for part of the timeline: a logo, a watermark,
/// or picture-in-picture. Its `clip` supplies the media (its `sourceRange` is the part used, its
/// `video` settings the picture processing); `start` is its place on the timeline.
struct Overlay: Identifiable {
    let id: UUID
    var clip: Clip
    var start: Double
    var layout = OverlayLayout()

    static let minDuration = 0.2

    init(id: UUID = UUID(), clip: Clip, start: Double) {
        self.id = id
        var clip = clip
        clip.speed = 1
        clip.transition = nil
        // Overlay sound stays off until it is turned on.
        clip.audio.isMuted = true
        self.clip = clip
        self.start = start
        if clip.isStill {
            // A logo: small, top right.
            layout.width = 0.15
            layout.apply(.topRight, aspect: clip.aspectRatio, outputAspect: 16.0 / 9.0)
        } else {
            // Picture-in-picture: a third of the width, bottom right, framed.
            layout.width = 0.33
            layout.border = true
            layout.apply(.bottomRight, aspect: clip.aspectRatio, outputAspect: 16.0 / 9.0)
        }
    }

    var name: String { clip.name }
    var duration: Double { clip.usedDuration.seconds }
    var end: Double { start + duration }
    /// Whether the overlay's sound is heard.
    var isAudible: Bool { clip.hasAudio && !clip.audio.isMuted }
}
