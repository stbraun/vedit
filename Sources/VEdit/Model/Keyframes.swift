import Foundation

/// The picture of a clip at one moment: colour correction and framing (zoom and position).
/// `time` is in seconds of the original media, so trimming and splitting keep keyframes in place.
struct PictureKeyframe: Equatable, Sendable, Codable {
    var time: Double
    var color = ColorAdjustments()
    var framing = Motion.Framing()
}

/// Colour and framing changing over a clip: values are interpolated between keyframes and held
/// before the first and after the last. Replaces the clip's colour correction and pan & zoom.
struct PictureAnimation: Equatable, Sendable, Codable {
    /// Sorted by time.
    private(set) var keyframes: [PictureKeyframe]

    init(_ keyframes: [PictureKeyframe]) {
        self.keyframes = keyframes.sorted { $0.time < $1.time }
    }

    /// The interpolated picture at `time` (media seconds).
    func values(at time: Double) -> PictureKeyframe {
        guard let first = keyframes.first, let last = keyframes.last else { return PictureKeyframe(time: time) }
        if time <= first.time { return PictureKeyframe(time: time, color: first.color, framing: first.framing) }
        if time >= last.time { return PictureKeyframe(time: time, color: last.color, framing: last.framing) }
        let index = keyframes.lastIndex { $0.time <= time } ?? 0
        let a = keyframes[index], b = keyframes[index + 1]
        let t = b.time > a.time ? (time - a.time) / (b.time - a.time) : 0
        return PictureKeyframe(time: time, color: .mix(a.color, b.color, t), framing: .mix(a.framing, b.framing, t))
    }

    func index(near time: Double, tolerance: Double) -> Int? {
        keyframes.indices.min { abs(keyframes[$0].time - time) < abs(keyframes[$1].time - time) }
            .flatMap { abs(keyframes[$0].time - time) <= tolerance ? $0 : nil }
    }

    /// Changes the picture at `time`: the keyframe there, or a new one with the values seen there.
    mutating func update(at time: Double, tolerance: Double, _ change: (inout PictureKeyframe) -> Void) {
        if let index = index(near: time, tolerance: tolerance) {
            change(&keyframes[index])
        } else {
            var keyframe = values(at: time)
            change(&keyframe)
            keyframes.append(keyframe)
            keyframes.sort { $0.time < $1.time }
        }
    }

    mutating func remove(at index: Int) {
        guard keyframes.indices.contains(index) else { return }
        keyframes.remove(at: index)
    }
}

extension ColorAdjustments {
    static func mix(_ a: ColorAdjustments, _ b: ColorAdjustments, _ t: Double) -> ColorAdjustments {
        func lerp(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        return ColorAdjustments(exposure: lerp(a.exposure, b.exposure), contrast: lerp(a.contrast, b.contrast),
                                saturation: lerp(a.saturation, b.saturation), temperature: lerp(a.temperature, b.temperature),
                                tint: lerp(a.tint, b.tint))
    }
}

extension Motion.Framing {
    /// Zoom changes geometrically (steady on screen), the centre linearly.
    static func mix(_ a: Motion.Framing, _ b: Motion.Framing, _ t: Double) -> Motion.Framing {
        let a = a.clamped, b = b.clamped
        return Motion.Framing(zoom: a.zoom * pow(b.zoom / a.zoom, t), centerX: a.centerX + (b.centerX - a.centerX) * t,
                              centerY: a.centerY + (b.centerY - a.centerY) * t).clamped
    }

    var isNeutral: Bool { clamped.zoom <= 1.0001 }
}

/// A point of a clip's volume line: extra gain in dB at a moment (seconds of the original media).
struct VolumeKeyframe: Equatable, Sendable, Codable {
    var time: Double
    var gainDB: Double

    static let range: ClosedRange<Double> = -40...12
}

extension AudioSettings {
    /// Extra gain from the volume keyframes at `time` (media seconds): interpolated in dB, held
    /// outside them; 0 without keyframes.
    func keyframeGainDB(at time: Double) -> Double {
        guard let frames = volumeKeyframes, let first = frames.first, let last = frames.last else { return 0 }
        if time <= first.time { return first.gainDB }
        if time >= last.time { return last.gainDB }
        let index = frames.lastIndex { $0.time <= time } ?? 0
        let a = frames[index], b = frames[index + 1]
        let t = b.time > a.time ? (time - a.time) / (b.time - a.time) : 0
        return a.gainDB + (b.gainDB - a.gainDB) * t
    }

    /// Adds or changes the volume keyframe at `time` (within `tolerance`); keeps them sorted.
    mutating func setVolumeKeyframe(at time: Double, gainDB: Double, tolerance: Double) {
        var frames = volumeKeyframes ?? []
        let gain = min(max(gainDB, VolumeKeyframe.range.lowerBound), VolumeKeyframe.range.upperBound)
        if let index = frames.firstIndex(where: { abs($0.time - time) <= tolerance }) {
            frames[index].gainDB = gain
        } else {
            frames.append(VolumeKeyframe(time: time, gainDB: gain))
            frames.sort { $0.time < $1.time }
        }
        volumeKeyframes = frames
    }

    mutating func removeVolumeKeyframe(at index: Int) {
        guard var frames = volumeKeyframes, frames.indices.contains(index) else { return }
        frames.remove(at: index)
        volumeKeyframes = frames.isEmpty ? nil : frames
    }
}
