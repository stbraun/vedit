import AVFoundation
import Observation

/// While a trim handle is dragged, shows the source frame at the new start or end point over the
/// player. It reads straight from the clip's file, so it also works when un-trimming beyond the
/// part that is currently in the joined sequence.
@MainActor
@Observable
final class TrimPreview {
    private(set) var image: CGImage?
    private(set) var caption: String?
    var isActive: Bool { caption != nil }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generator: (clipID: Clip.ID, generator: AVAssetImageGenerator)?

    func show(_ clip: Clip, at sourceTime: CMTime, caption: String) {
        self.caption = caption
        let generator = generator(for: clip)
        generator.cancelAllCGImageGeneration()
        task?.cancel()
        task = Task {
            for await result in generator.images(for: [sourceTime]) {
                guard !Task.isCancelled, isActive, let image = try? result.image else { return }
                self.image = image
            }
        }
    }

    func hide() {
        task?.cancel()
        generator?.generator.cancelAllCGImageGeneration()
        image = nil
        caption = nil
    }

    private func generator(for clip: Clip) -> AVAssetImageGenerator {
        if let generator, generator.clipID == clip.id { return generator.generator }
        let generator = AVAssetImageGenerator(asset: clip.asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 1920, height: 1920)
        self.generator = (clip.id, generator)
        return generator
    }
}
