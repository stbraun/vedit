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

    /// 0…1 opacity `time` seconds into an overlay of `duration`, fades included.
    func opacity(at time: Double, duration: Double) -> Double {
        opacity * FrameRenderer.fadeLevel(at: time, duration: duration, fadeIn: fadeIn, fadeOut: fadeOut)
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
