import AVFoundation
import Observation

/// While a trim handle is dragged, shows the source frame at the new start or end point over the
/// player. It reads straight from the clip's file, so it also works when un-trimming beyond the
/// part that is currently in the joined sequence. Roll, slip and slide edits show two frames side
/// by side: the two sides of the edit.
@MainActor
@Observable
final class TrimPreview {
    private(set) var image: CGImage?
    private(set) var caption: String?
    /// The right-hand frame of a two-up preview.
    private(set) var secondImage: CGImage?
    private(set) var secondCaption: String?
    var isActive: Bool { caption != nil }
    var isTwoUp: Bool { secondCaption != nil }

    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var generators: [Clip.ID: AVAssetImageGenerator] = [:]

    func show(_ clip: Clip, at sourceTime: CMTime, caption: String) {
        cancel()
        self.caption = caption
        secondCaption = nil
        secondImage = nil
        load(clip, at: sourceTime) { self.image = $0 }
    }

    /// Two frames side by side: `left` and `right` are (clip, source time, caption).
    func showPair(_ left: (Clip, CMTime, String), _ right: (Clip, CMTime, String)) {
        cancel()
        caption = left.2
        secondCaption = right.2
        load(left.0, at: left.1) { self.image = $0 }
        load(right.0, at: right.1) { self.secondImage = $0 }
    }

    func hide() {
        cancel()
        image = nil
        caption = nil
        secondImage = nil
        secondCaption = nil
    }

    private func cancel() {
        for task in tasks { task.cancel() }
        tasks = []
        for generator in generators.values { generator.cancelAllCGImageGeneration() }
    }

    private func load(_ clip: Clip, at sourceTime: CMTime, into assign: @escaping @MainActor (CGImage) -> Void) {
        let generator = generator(for: clip)
        tasks.append(Task {
            for await result in generator.images(for: [sourceTime]) {
                guard !Task.isCancelled, isActive, let image = try? result.image else { return }
                assign(image)
            }
        })
    }

    private func generator(for clip: Clip) -> AVAssetImageGenerator {
        if let generator = generators[clip.id] { return generator }
        if generators.count >= 4 { generators.removeAll() }
        let generator = AVAssetImageGenerator(asset: clip.asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 1920, height: 1920)
        generators[clip.id] = generator
        return generator
    }
}
