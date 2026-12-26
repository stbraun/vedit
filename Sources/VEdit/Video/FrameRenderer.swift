import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation
import Synchronization

/// What the renderer needs to draw one clip's picture at a given time.
struct ClipRender: Sendable {
    /// The source track's `preferredTransform` (its orientation).
    let sourceTransform: CGAffineTransform
    let video: VideoSettings
    /// The clip's place on the timeline, in seconds (for fades).
    let timelineStart: Double
    let timelineDuration: Double
}

/// What the renderer needs to draw one overlay at a given time.
struct OverlayRender: Sendable {
    let sourceTransform: CGAffineTransform
    /// Picture processing (crop, orientation, colour, look); fit and fades are not used.
    let video: VideoSettings
    let layout: OverlayLayout
    /// The overlay's place on the timeline, in seconds.
    let start: Double
    let duration: Double
}

/// The image-processing pipeline, as pure Core Image functions. Images use Core Image coordinates
/// (origin bottom left); every step returns an image whose extent starts at the origin.
enum FrameRenderer {
    // MARK: Clip pipeline

    /// orientation → crop → rotate/flip → blur → colour → grade → look/LUT → fit into `renderSize` → fade.
    static func process(_ source: CIImage, clip: ClipRender, renderSize: CGSize, time: Double) -> CIImage {
        var image = orient(source, transform: clip.sourceTransform)
        image = crop(image, clip.video.crop)
        image = rotateAndFlip(image, rotation: clip.video.rotation,
                              flipHorizontal: clip.video.flipHorizontal, flipVertical: clip.video.flipVertical)
        if let blur = clip.video.privacyBlur { image = applyPrivacyBlur(image, blur) }
        image = adjustColor(image, clip.video.color)
        if let grade = clip.video.grade { image = applyGrade(image, grade) }
        image = applyLook(image, look: clip.video.look, lut: clip.video.lut, intensity: clip.video.lookIntensity)
        let framing = clip.video.motion.map { motion in
            motion.framing(at: clip.timelineDuration > 0 ? (time - clip.timelineStart) / clip.timelineDuration : 0)
        }
        image = place(image, in: renderSize, mode: clip.video.fit, framing: framing)
        let fade = fadeLevel(at: time - clip.timelineStart, duration: clip.timelineDuration,
                             fadeIn: clip.video.fadeIn, fadeOut: clip.video.fadeOut)
        return fade < 1 ? scaleBrightness(image, by: fade) : image
    }

    /// An overlay's picture placed in the output frame (transparent elsewhere), or nil when it is
    /// invisible at `time`. Alpha in the source (a PNG logo) is kept.
    static func processOverlay(_ source: CIImage, overlay: OverlayRender, renderSize: CGSize, time: Double) -> CIImage? {
        guard time >= overlay.start - 1e-6, time < overlay.start + overlay.duration else { return nil }
        let layout = overlay.layout.resolved(at: time - overlay.start)
        let opacity = layout.opacity(at: time - overlay.start, duration: overlay.duration)
        guard opacity > 0 else { return nil }
        var image = orient(source, transform: overlay.sourceTransform)
        image = crop(image, overlay.video.crop)
        image = rotateAndFlip(image, rotation: overlay.video.rotation,
                              flipHorizontal: overlay.video.flipHorizontal, flipVertical: overlay.video.flipVertical)
        if let blur = overlay.video.privacyBlur { image = applyPrivacyBlur(image, blur) }
        if overlay.video.removesBackground == true { image = removeBackground(image) }
        if let key = overlay.video.chromaKey { image = applyChromaKey(image, key) }
        image = adjustColor(image, overlay.video.color)
        if let grade = overlay.video.grade { image = applyGrade(image, grade) }
        image = applyLook(image, look: overlay.video.look, lut: overlay.video.lut, intensity: overlay.video.lookIntensity)
        guard image.extent.width > 0, image.extent.height > 0 else { return nil }

        let frame = overlayFrame(layout, aspect: image.extent.width / image.extent.height, renderSize: renderSize)
        let scale = frame.width / image.extent.width
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: frame.minX, y: frame.minY))
        if layout.border {
            let line = max(2, (renderSize.height * 0.004).rounded())
            image = image.composited(over: CIImage(color: .white).cropped(to: frame.insetBy(dx: -line, dy: -line)))
        }
        if opacity < 1 {
            // Premultiplied pixels: colour and alpha scale together.
            let f = CGFloat(opacity)
            let filter = CIFilter.colorMatrix()
            filter.inputImage = image
            filter.aVector = CIVector(x: 0, y: 0, z: 0, w: f)
            image = filter.outputImage ?? image
        }
        return image
    }

    /// The overlay's rectangle in Core Image coordinates (origin bottom left) for a picture with
    /// aspect ratio `aspect` (width / height).
    static func overlayFrame(_ layout: OverlayLayout, aspect: Double, renderSize: CGSize) -> CGRect {
        let width = renderSize.width * min(max(layout.width, OverlayLayout.widthRange.lowerBound), OverlayLayout.widthRange.upperBound)
        let height = width / max(aspect, 0.01)
        let centerX = layout.centerX * renderSize.width
        let centerY = (1 - layout.centerY) * renderSize.height
        return CGRect(x: centerX - width / 2, y: centerY - height / 2, width: width, height: height)
    }

    /// Applies a track's `preferredTransform` (defined in AVFoundation's y-down coordinates).
    static func orient(_ image: CIImage, transform: CGAffineTransform) -> CIImage {
        let angle = atan2(transform.b, transform.a) * 180 / .pi
        let mirrored = transform.a * transform.d - transform.b * transform.c < 0
        // A positive angle turns the picture clockwise on screen (y-down), which in Core Image's
        // y-up space is a negative rotation.
        var turned = image.transformed(by: CGAffineTransform(rotationAngle: -angle.rounded() * .pi / 180))
        if mirrored { turned = turned.transformed(by: CGAffineTransform(scaleX: -1, y: 1)) }
        return normalized(turned)
    }

    static func crop(_ image: CIImage, _ insets: CropInsets) -> CIImage {
        guard !insets.isZero else { return image }
        let extent = image.extent
        let clamp = { (value: Double) in min(max(value, 0), CropInsets.maxInset) }
        // Whole pixels, rounded (not `integral`, which turns 110.000001 into 111).
        let rect = CGRect(
            x: (extent.minX + extent.width * clamp(insets.left)).rounded(),
            y: (extent.minY + extent.height * clamp(insets.bottom)).rounded(),
            width: max(1, (extent.width * (1 - clamp(insets.left) - clamp(insets.right))).rounded()),
            height: max(1, (extent.height * (1 - clamp(insets.top) - clamp(insets.bottom))).rounded()))
        return normalized(image.cropped(to: rect))
    }

    static func rotateAndFlip(_ image: CIImage, rotation: Rotation, flipHorizontal: Bool, flipVertical: Bool) -> CIImage {
        var result = image
        if rotation != .none {
            // Clockwise on screen = negative angle in Core Image's y-up space.
            result = normalized(result.transformed(by: CGAffineTransform(rotationAngle: -Double(rotation.rawValue) * .pi / 180)))
        }
        if flipHorizontal { result = normalized(result.transformed(by: CGAffineTransform(scaleX: -1, y: 1))) }
        if flipVertical { result = normalized(result.transformed(by: CGAffineTransform(scaleX: 1, y: -1))) }
        return result
    }

    static func adjustColor(_ image: CIImage, _ color: ColorAdjustments) -> CIImage {
        guard !color.isNeutral else { return image }
        var result = image
        if color.exposure != 0 {
            let filter = CIFilter.exposureAdjust()
            filter.inputImage = result
            filter.ev = Float(color.exposure)
            result = filter.outputImage ?? result
        }
        if color.temperature != 0 || color.tint != 0 {
            let filter = CIFilter.temperatureAndTint()
            filter.inputImage = result
            // CITemperatureAndTint maps `neutral` onto `targetNeutral`: declaring the picture's light
            // warmer (higher K) than the target pushes it towards red; a positive tint towards magenta.
            filter.neutral = CIVector(x: 6500 + color.temperature, y: color.tint)
            filter.targetNeutral = CIVector(x: 6500, y: 0)
            result = filter.outputImage ?? result
        }
        if color.contrast != 1 || color.saturation != 1 {
            let filter = CIFilter.colorControls()
            filter.inputImage = result
            filter.contrast = Float(color.contrast)
            filter.saturation = Float(color.saturation)
            result = filter.outputImage ?? result
        }
        return result.cropped(to: image.extent)
    }

    static func applyLook(_ image: CIImage, look: Look, lut: ColorCube?, intensity: Double) -> CIImage {
        guard look != .none || lut != nil, intensity > 0 else { return image }
        var styled = lookFilter(look, image)
        if let lut {
            let filter = CIFilter.colorCubeWithColorSpace()
            filter.inputImage = styled
            filter.cubeDimension = Float(lut.dimension)
            filter.cubeData = lut.data
            filter.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            styled = filter.outputImage ?? styled
        }
        styled = styled.cropped(to: image.extent)
        guard intensity < 1 else { return styled }
        let mix = CIFilter.dissolveTransition()
        mix.inputImage = image
        mix.targetImage = styled
        mix.time = Float(intensity)
        return mix.outputImage?.cropped(to: image.extent) ?? styled
    }

    private static func lookFilter(_ look: Look, _ image: CIImage) -> CIImage {
        func photoEffect(_ name: String) -> CIImage { image.applyingFilter(name) }
        switch look {
        case .none: return image
        case .blackAndWhite: return photoEffect("CIPhotoEffectMono")
        case .noir: return photoEffect("CIPhotoEffectNoir")
        case .fade: return photoEffect("CIPhotoEffectFade")
        case .chrome: return photoEffect("CIPhotoEffectChrome")
        case .instant: return photoEffect("CIPhotoEffectInstant")
        case .sepia:
            let filter = CIFilter.sepiaTone()
            filter.inputImage = image
            filter.intensity = 0.9
            return filter.outputImage ?? image
        case .vivid:
            let vibrance = CIFilter.vibrance()
            vibrance.inputImage = image
            vibrance.amount = 0.7
            return adjustColor(vibrance.outputImage ?? image, ColorAdjustments(contrast: 1.08, saturation: 1.2))
        case .cool:
            return adjustColor(image, ColorAdjustments(temperature: -1200, tint: 5))
        case .warm:
            return adjustColor(image, ColorAdjustments(temperature: 1200, tint: -5))
        }
    }

    /// Scales and centres `image` into an output of `renderSize` over black: `fit` shows all of
    /// it (letterboxing), `fill` covers the output (cropping). A `framing` (Ken Burns) then zooms
    /// into that frame; both are applied in one step, so zooming uses the source's full resolution.
    static func place(_ image: CIImage, in renderSize: CGSize, mode: FitMode, framing: Motion.Framing? = nil) -> CIImage {
        let output = CGRect(origin: .zero, size: renderSize)
        let black = CIImage(color: .black).cropped(to: output)
        let size = image.extent.size
        guard size.width > 0, size.height > 0 else { return black }
        var transform = placement(of: size, in: renderSize, mode: mode)
        if let framing { transform = transform.concatenating(zoomTransform(framing.clamped, renderSize: renderSize)) }
        let placed = image.transformed(by: transform, highQualityDownsample: true)
        return placed.composited(over: black).cropped(to: output)
    }

    static func placement(of size: CGSize, in renderSize: CGSize, mode: FitMode) -> CGAffineTransform {
        let scaleX = renderSize.width / size.width, scaleY = renderSize.height / size.height
        let scale = mode == .fit ? min(scaleX, scaleY) : max(scaleX, scaleY)
        return CGAffineTransform(scaleX: scale, y: scale)
            .concatenating(CGAffineTransform(translationX: (renderSize.width - size.width * scale) / 2,
                                             y: (renderSize.height - size.height * scale) / 2))
    }

    /// Zooms the output frame into `framing`: its centre moves to the frame's centre, scaled by its zoom.
    static func zoomTransform(_ framing: Motion.Framing, renderSize: CGSize) -> CGAffineTransform {
        let w = renderSize.width, h = renderSize.height
        // Framing y counts from the top; Core Image's from the bottom.
        return CGAffineTransform(translationX: -framing.centerX * w, y: -(1 - framing.centerY) * h)
            .concatenating(CGAffineTransform(scaleX: framing.zoom, y: framing.zoom))
            .concatenating(CGAffineTransform(translationX: w / 2, y: h / 2))
    }

    /// Curve tables per grade.
    private static let gradeTables = Mutex<[ColorGrade: Data]>([:])
    static let gradeTableSize = 256

    /// Lift/gamma/gain and curves as one table per channel, on Rec. 709 encoded values.
    static func applyGrade(_ image: CIImage, _ grade: ColorGrade) -> CIImage {
        guard !grade.isNeutral else { return image }
        let data = gradeTables.withLock { tables in
            if let data = tables[grade] { return data }
            let data = grade.table(count: gradeTableSize).withUnsafeBufferPointer { Data(buffer: $0) }
            if tables.count > 32 { tables.removeAll() }
            tables[grade] = data
            return data
        }
        let filter = CIFilter.colorCurves()
        filter.inputImage = image
        filter.curvesData = data
        filter.curvesDomain = CIVector(x: 0, y: 1)
        filter.colorSpace = CGColorSpace(name: CGColorSpace.itur_709)
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }

    /// Colour cubes per key setting; building one takes a few milliseconds.
    private static let keyCubes = Mutex<[ChromaKey: Data]>([:])
    static let keyCubeDimension = 48

    /// Makes the key colour transparent (premultiplied alpha) and takes its spill out of the rest.
    static func applyChromaKey(_ image: CIImage, _ key: ChromaKey) -> CIImage {
        let data = keyCubes.withLock { cubes in
            if let data = cubes[key] { return data }
            let data = key.cubeData(dimension: keyCubeDimension)
            if cubes.count > 16 { cubes.removeAll() }
            cubes[key] = data
            return data
        }
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = image
        filter.cubeDimension = Float(keyCubeDimension)
        filter.cubeData = data
        filter.colorSpace = CGColorSpace(name: CGColorSpace.itur_709)
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }

    /// Level of a fade from/to black at `time` seconds into a clip of `duration`.
    static func fadeLevel(at time: Double, duration: Double, fadeIn: Double, fadeOut: Double) -> Double {
        let half = max(duration / 2, 0)
        let fadeIn = min(max(fadeIn, 0), half), fadeOut = min(max(fadeOut, 0), half)
        var level = 1.0
        if fadeIn > 0, time < fadeIn { level = min(level, max(time, 0) / fadeIn) }
        if fadeOut > 0, time > duration - fadeOut { level = min(level, max(duration - time, 0) / fadeOut) }
        return level
    }

    /// Multiplies the colour (not alpha) by `factor`: 0 is black.
    static func scaleBrightness(_ image: CIImage, by factor: Double) -> CIImage {
        let f = CGFloat(max(0, factor))
        let filter = CIFilter.colorMatrix()
        filter.inputImage = image
        filter.rVector = CIVector(x: f, y: 0, z: 0, w: 0)
        filter.gVector = CIVector(x: 0, y: f, z: 0, w: 0)
        filter.bVector = CIVector(x: 0, y: 0, z: f, w: 0)
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }

    // MARK: Transitions

    /// Blends the outgoing picture `from` into the incoming `to`; `progress` runs 0...1.
    static func transition(from: CIImage, to: CIImage, kind: Transition.Kind, progress: Double) -> CIImage {
        let p = min(max(progress, 0), 1)
        switch kind {
        case .crossDissolve:
            let filter = CIFilter.dissolveTransition()
            filter.inputImage = from
            filter.targetImage = to
            filter.time = Float(p)
            return (filter.outputImage ?? to).cropped(to: to.extent)
        case .dipToBlack:
            return p < 0.5 ? scaleBrightness(from, by: 1 - 2 * p) : scaleBrightness(to, by: 2 * p - 1)
        }
    }

    // MARK: Titles

    /// Draws the visible titles over `image` (size `renderSize`) at `time` timeline seconds.
    static func overlay(_ titles: [TitleOverlay], on image: CIImage, renderSize: CGSize, time: Double,
                        titleImage: (TitleOverlay) -> CIImage?) -> CIImage {
        var result = image
        for title in titles {
            let opacity = title.opacity(at: time)
            guard opacity > 0, let picture = titleImage(title) else { continue }
            let origin = titleOrigin(title, size: picture.extent.size, renderSize: renderSize)
            var placed = picture.transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
            if opacity < 1 {
                let filter = CIFilter.colorMatrix()
                filter.inputImage = placed
                filter.aVector = CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity))
                placed = filter.outputImage ?? placed
            }
            result = placed.composited(over: result)
        }
        return result.cropped(to: CGRect(origin: .zero, size: renderSize))
    }

    static func titleOrigin(_ title: TitleOverlay, size: CGSize, renderSize: CGSize) -> CGPoint {
        let margin = renderSize.height * 0.06
        let centeredX = (renderSize.width - size.width) / 2
        switch title.position {
        case .top: return CGPoint(x: centeredX, y: renderSize.height - margin - size.height)
        case .center: return CGPoint(x: centeredX, y: (renderSize.height - size.height) / 2)
        case .bottom: return CGPoint(x: centeredX, y: margin)
        case .lowerThird: return CGPoint(x: margin * 1.5, y: renderSize.height * 0.18)
        }
    }

    /// Renders a title's text (and optional background box) at the size it has in `renderSize`.
    static func renderTitle(_ title: TitleOverlay, renderSize: CGSize) -> CIImage? {
        let text = title.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let fontSize = max(8, title.size * renderSize.height)
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let color = CGColor(srgbRed: title.red, green: title.green, blue: title.blue, alpha: 1)
        var alignment = title.position == .lowerThird ? CTTextAlignment.left : CTTextAlignment.center
        let paragraph = withUnsafeBytes(of: &alignment) { bytes in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size,
                                                  value: bytes.baseAddress!)
            return CTParagraphStyleCreate(&setting, 1)
        }
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let maxWidth = renderSize.width * 0.88
        let textSize = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(), nil, CGSize(width: maxWidth, height: .greatestFiniteMagnitude), nil)
        let padding = title.showsBackground ? fontSize * 0.35 : fontSize * 0.15
        let width = Int((textSize.width + 2 * padding).rounded(.up))
        let height = Int((textSize.height + 2 * padding).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        if title.showsBackground {
            context.setFillColor(CGColor(gray: 0, alpha: 0.55))
            context.addPath(CGPath(roundedRect: bounds, cornerWidth: padding, cornerHeight: padding, transform: nil))
            context.fillPath()
        } else {
            context.setShadow(offset: CGSize(width: 0, height: -fontSize * 0.04), blur: fontSize * 0.15,
                              color: CGColor(gray: 0, alpha: 0.8))
        }
        let textRect = CGRect(x: padding, y: padding, width: textSize.width.rounded(.up), height: textSize.height.rounded(.up))
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(), CGPath(rect: textRect, transform: nil), nil)
        CTFrameDraw(frame, context)
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    // MARK: Helpers

    /// Moves an image so its extent starts at the origin.
    static func normalized(_ image: CIImage) -> CIImage {
        let extent = image.extent
        guard extent.minX != 0 || extent.minY != 0 else { return image }
        return image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
    }
}
