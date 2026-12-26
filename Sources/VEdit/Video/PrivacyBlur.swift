import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// Hides faces (found in every frame) and fixed regions of the picture by blurring or pixelating.
struct PrivacyBlur: Equatable, Sendable, Codable {
    enum Style: String, CaseIterable, Identifiable, Sendable, Codable {
        case blur, pixelate
        var id: String { rawValue }
        var title: String { self == .blur ? "Blur" : "Pixelate" }
    }

    /// A rectangle in the (oriented, cropped) picture: fractions, origin top left.
    struct Region: Equatable, Identifiable, Sendable, Codable {
        var id = UUID()
        var x = 0.35, y = 0.35, width = 0.3, height = 0.3
    }

    var blursFaces = false
    var regions: [Region] = []
    var style: Style = .blur
    /// 0...1.
    var strength = 0.6

    var isActive: Bool { blursFaces || !regions.isEmpty }
}

extension FrameRenderer {
    /// Blurs or pixelates the faces and regions of `blur` in `image`.
    static func applyPrivacyBlur(_ image: CIImage, _ blur: PrivacyBlur) -> CIImage {
        guard blur.isActive else { return image }
        let extent = image.extent
        var rects = blur.regions.map { region in
            CGRect(x: extent.minX + region.x * extent.width,
                   y: extent.minY + (1 - region.y - region.height) * extent.height,
                   width: region.width * extent.width, height: region.height * extent.height)
        }
        if blur.blursFaces { rects += faceRectangles(in: image) }
        rects = rects.map { $0.intersection(extent) }.filter { !$0.isNull && $0.width >= 1 && $0.height >= 1 }
        guard !rects.isEmpty else { return image }

        let size = min(extent.width, extent.height)
        let strength = min(max(blur.strength, 0), 1)
        let effect: CIImage
        switch blur.style {
        case .blur:
            let filter = CIFilter.gaussianBlur()
            filter.inputImage = image.clampedToExtent()
            filter.radius = Float(size * (0.01 + 0.05 * strength))
            effect = filter.outputImage ?? image
        case .pixelate:
            let filter = CIFilter.pixellate()
            filter.inputImage = image.clampedToExtent()
            filter.scale = Float(max(4, size * (0.015 + 0.05 * strength)))
            filter.center = CGPoint(x: extent.minX, y: extent.minY)
            effect = filter.outputImage ?? image
        }
        var mask = CIImage(color: .black).cropped(to: extent)
        for rect in rects { mask = CIImage(color: .white).cropped(to: rect).composited(over: mask) }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = effect.cropped(to: extent)
        blend.backgroundImage = image
        blend.maskImage = mask
        return (blend.outputImage ?? image).cropped(to: extent)
    }

    /// Faces in `image` (Core Image coordinates), enlarged a little so hair and chin are covered.
    static func faceRectangles(in image: CIImage) -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let extent = image.extent
        return (request.results ?? []).map { face in
            let box = face.boundingBox
            let rect = CGRect(x: extent.minX + box.minX * extent.width, y: extent.minY + box.minY * extent.height,
                              width: box.width * extent.width, height: box.height * extent.height)
            return rect.insetBy(dx: -rect.width * 0.2, dy: -rect.height * 0.3)
        }
    }

    /// Keeps the people in `image` and makes everything else transparent (Vision person
    /// segmentation).
    static func removeBackground(_ image: CIImage) -> CIImage {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return image
        }
        guard let buffer = request.results?.first?.pixelBuffer else { return image }
        let extent = image.extent
        var mask = CIImage(cvPixelBuffer: buffer)
        mask = mask.transformed(by: CGAffineTransform(scaleX: extent.width / mask.extent.width,
                                                      y: extent.height / mask.extent.height))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
        let blend = CIFilter.blendWithMask()
        blend.inputImage = image
        blend.backgroundImage = CIImage(color: .clear).cropped(to: extent)
        blend.maskImage = mask
        return (blend.outputImage ?? image).cropped(to: extent)
    }
}
