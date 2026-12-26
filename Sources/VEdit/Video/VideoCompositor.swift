import AVFoundation
import CoreImage
import Synchronization

/// One time slice of the joined video: the clips visible in it (one, or two during a
/// transition), then the overlays and titles to draw on top.
final class CompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    struct Layer: Sendable {
        let trackID: CMPersistentTrackID
        let clip: ClipRender
    }

    struct OverlayLayer: Sendable {
        let trackID: CMPersistentTrackID
        let overlay: OverlayRender
    }

    struct TransitionRender: Sendable {
        let kind: Transition.Kind
        let start: Double
        let duration: Double
    }

    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    /// Draw order: the outgoing clip first.
    let layers: [Layer]
    let transition: TransitionRender?
    /// Draw order: bottom first.
    let overlays: [OverlayLayer]
    let titles: [TitleOverlay]

    init(timeRange: CMTimeRange, layers: [Layer], transition: TransitionRender?,
         overlays: [OverlayLayer] = [], titles: [TitleOverlay]) {
        self.timeRange = timeRange
        self.layers = layers
        self.transition = transition
        self.overlays = overlays
        self.titles = titles
        requiredSourceTrackIDs = (layers.map(\.trackID) + overlays.map(\.trackID)).map { NSNumber(value: $0) }
    }
}

/// Renders every frame of the joined video with Core Image (`FrameRenderer`), for preview,
/// export and frame grabs alike.
final class VideoCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]

    private static let colorSpace = CGColorSpace(name: CGColorSpace.itur_709)!
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let queue = DispatchQueue(label: "vedit.compositor", qos: .userInitiated)
    private let titleCache = Mutex<[TitleCacheKey: CIImage]>([:])

    private struct TitleCacheKey: Hashable {
        let title: TitleOverlay
        let width: Double
        let height: Double
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let job = RequestBox(request)
        queue.async { [self] in
            render(job.request)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        queue.sync {}
    }

    private func render(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? CompositionInstruction,
              let output = request.renderContext.newPixelBuffer()
        else {
            request.finish(with: NSError(domain: "VEdit.VideoCompositor", code: 1))
            return
        }
        let renderSize = request.renderContext.size
        let time = request.compositionTime.seconds

        let pictures = instruction.layers.compactMap { layer -> CIImage? in
            guard let frame = request.sourceFrame(byTrackID: layer.trackID) else { return nil }
            // Source frames arrive as untagged BGRA in the composition's Rec. 709 space.
            let source = CIImage(cvPixelBuffer: frame, options: [.colorSpace: Self.colorSpace])
            return FrameRenderer.process(source, clip: layer.clip, renderSize: renderSize, time: time)
        }
        var image: CIImage
        if let transition = instruction.transition, pictures.count == 2 {
            let progress = transition.duration > 0 ? (time - transition.start) / transition.duration : 1
            image = FrameRenderer.transition(from: pictures[0], to: pictures[1], kind: transition.kind, progress: progress)
        } else {
            image = pictures.last ?? CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: renderSize))
        }
        for layer in instruction.overlays {
            guard let frame = request.sourceFrame(byTrackID: layer.trackID) else { continue }
            let source = CIImage(cvPixelBuffer: frame, options: [.colorSpace: Self.colorSpace])
            if let picture = FrameRenderer.processOverlay(source, overlay: layer.overlay, renderSize: renderSize, time: time) {
                image = picture.composited(over: image)
            }
        }
        image = image.cropped(to: CGRect(origin: .zero, size: renderSize))
        image = FrameRenderer.overlay(instruction.titles, on: image, renderSize: renderSize, time: time) { title in
            cachedTitle(title, renderSize: renderSize)
        }
        context.render(image, to: output, bounds: CGRect(origin: .zero, size: renderSize), colorSpace: Self.colorSpace)
        // Tag the frame as Rec. 709, or consumers read the BGRA values as sRGB (a visible colour shift).
        CVBufferSetAttachment(output, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        request.finish(withComposedVideoFrame: output)
    }

    private func cachedTitle(_ title: TitleOverlay, renderSize: CGSize) -> CIImage? {
        var key = title
        // Timing doesn't change the picture.
        key.start = 0
        key.duration = 0
        key.fadeIn = 0
        key.fadeOut = 0
        key.follow = nil
        let cacheKey = TitleCacheKey(title: key, width: renderSize.width, height: renderSize.height)
        if let image = titleCache.withLock({ $0[cacheKey] }) { return image }
        guard let image = FrameRenderer.renderTitle(title, renderSize: renderSize) else { return nil }
        titleCache.withLock { cache in
            if cache.count > 64 { cache.removeAll() }
            cache[cacheKey] = image
        }
        return image
    }

    /// Carries the request to the render queue; AVFoundation allows finishing it from any thread.
    private struct RequestBox: @unchecked Sendable {
        let request: AVAsynchronousVideoCompositionRequest
        init(_ request: AVAsynchronousVideoCompositionRequest) { self.request = request }
    }
}
