import CoreImage
import Testing
@testable import VEdit

/// The Core Image pipeline on synthetic pictures; no movies needed.
struct VideoRenderTests {
    private static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])

    private struct RGB { var r, g, b: Double }

    /// Mean sRGB colour (0...1) of `rect` in `image`.
    private func mean(_ image: CIImage, in rect: CGRect? = nil) -> RGB {
        let rect = rect ?? image.extent
        let filter = CIFilter.areaAverage()
        filter.inputImage = image
        filter.extent = rect
        var pixel = [Float](repeating: 0, count: 4)
        Self.context.render(filter.outputImage!, toBitmap: &pixel, rowBytes: 16,
                            bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf,
                            colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return RGB(r: Double(pixel[0]), g: Double(pixel[1]), b: Double(pixel[2]))
    }

    private func solid(_ r: Double, _ g: Double, _ b: Double, _ size: CGSize = CGSize(width: 200, height: 100)) -> CIImage {
        CIImage(color: CIColor(red: r, green: g, blue: b, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    /// 200×100: red left half, blue right half (Core Image coordinates, y up).
    private var leftRed: CIImage {
        solid(1, 0, 0, CGSize(width: 100, height: 100)).composited(over: solid(0, 0, 1))
    }

    /// 200×100: green top half, black bottom half.
    private var topGreen: CIImage {
        solid(0, 1, 0, CGSize(width: 200, height: 50))
            .transformed(by: CGAffineTransform(translationX: 0, y: 50))
            .composited(over: solid(0, 0, 0))
    }

    private func isRed(_ c: RGB) -> Bool { c.r > 0.9 && c.g < 0.1 && c.b < 0.1 }
    private func isBlue(_ c: RGB) -> Bool { c.b > 0.9 && c.r < 0.1 && c.g < 0.1 }

    // MARK: Orientation

    @Test func sourceRotationOf90DegreesTurnsClockwise() {
        // A track whose preferredTransform turns it 90° clockwise on screen: the left edge ends up on top.
        let transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 100, ty: 0)
        let image = FrameRenderer.orient(leftRed, transform: transform)
        #expect(image.extent == CGRect(x: 0, y: 0, width: 100, height: 200))
        #expect(isRed(mean(image, in: CGRect(x: 0, y: 100, width: 100, height: 100))))
        #expect(isBlue(mean(image, in: CGRect(x: 0, y: 0, width: 100, height: 100))))
    }

    @Test func extraRotationAndFlips() {
        let clockwise = FrameRenderer.rotateAndFlip(leftRed, rotation: .clockwise90, flipHorizontal: false, flipVertical: false)
        #expect(clockwise.extent.size == CGSize(width: 100, height: 200))
        #expect(isRed(mean(clockwise, in: CGRect(x: 0, y: 100, width: 100, height: 100))), "left goes to the top")

        let counter = FrameRenderer.rotateAndFlip(leftRed, rotation: .counterClockwise90, flipHorizontal: false, flipVertical: false)
        #expect(isRed(mean(counter, in: CGRect(x: 0, y: 0, width: 100, height: 100))), "left goes to the bottom")

        let flipped = FrameRenderer.rotateAndFlip(leftRed, rotation: .none, flipHorizontal: true, flipVertical: false)
        #expect(flipped.extent == leftRed.extent)
        #expect(isBlue(mean(flipped, in: CGRect(x: 0, y: 0, width: 100, height: 100))))

        let upsideDown = FrameRenderer.rotateAndFlip(topGreen, rotation: .none, flipHorizontal: false, flipVertical: true)
        #expect(mean(upsideDown, in: CGRect(x: 0, y: 0, width: 200, height: 50)).g > 0.9)
    }

    // MARK: Crop and placement

    @Test func cropKeepsTheChosenPart() {
        let cropped = FrameRenderer.crop(leftRed, CropInsets(left: 0, right: 0.45, top: 0.1, bottom: 0.1))
        #expect(cropped.extent == CGRect(x: 0, y: 0, width: 110, height: 80))
        #expect(isRed(mean(cropped, in: CGRect(x: 0, y: 0, width: 100, height: 80))))
        let clamped = FrameRenderer.crop(leftRed, CropInsets(left: 0.9))
        #expect(clamped.extent.width == 110, "insets are limited to 45 %")
    }

    @Test func fitLetterboxesAndFillCrops() {
        let tall = solid(1, 1, 1, CGSize(width: 100, height: 200))
        let fitted = FrameRenderer.place(tall, in: CGSize(width: 200, height: 100), mode: .fit)
        #expect(fitted.extent == CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(mean(fitted, in: CGRect(x: 0, y: 0, width: 70, height: 100)).r < 0.01, "black bars at the sides")
        #expect(mean(fitted, in: CGRect(x: 80, y: 0, width: 40, height: 100)).r > 0.99)

        let filled = FrameRenderer.place(tall, in: CGSize(width: 200, height: 100), mode: .fill)
        #expect(mean(filled).r > 0.99, "no bars")
    }

    // MARK: Colour

    @Test func exposureBrightens() {
        var color = ColorAdjustments()
        color.exposure = 1
        let grey = solid(0.4, 0.4, 0.4)
        #expect(mean(FrameRenderer.adjustColor(grey, color)).g > mean(grey).g + 0.1)
    }

    @Test func zeroSaturationIsGrey() {
        var color = ColorAdjustments()
        color.saturation = 0
        let result = mean(FrameRenderer.adjustColor(solid(0.8, 0.3, 0.1), color))
        #expect(abs(result.r - result.g) < 0.02 && abs(result.g - result.b) < 0.02)
    }

    @Test func contrastSpreadsTones() {
        var color = ColorAdjustments()
        color.contrast = 1.5
        #expect(mean(FrameRenderer.adjustColor(solid(0.8, 0.8, 0.8), color)).g > 0.82)
        #expect(mean(FrameRenderer.adjustColor(solid(0.2, 0.2, 0.2), color)).g < 0.18)
    }

    @Test func positiveTemperatureIsWarmer() {
        let grey = solid(0.5, 0.5, 0.5)
        var warm = ColorAdjustments()
        warm.temperature = 1500
        var cool = ColorAdjustments()
        cool.temperature = -1500
        let w = mean(FrameRenderer.adjustColor(grey, warm))
        let c = mean(FrameRenderer.adjustColor(grey, cool))
        #expect(w.r > w.b + 0.05, "warm: more red than blue (\(w))")
        #expect(c.b > c.r + 0.05, "cool: more blue than red (\(c))")
    }

    @Test func positiveTintIsMoreMagenta() {
        var color = ColorAdjustments()
        color.tint = 60
        let result = mean(FrameRenderer.adjustColor(solid(0.5, 0.5, 0.5), color))
        #expect(result.g < min(result.r, result.b) - 0.02, "magenta = less green (\(result))")
    }

    // MARK: Looks and LUTs

    @Test func blackAndWhiteRemovesColour() {
        let result = mean(FrameRenderer.applyLook(solid(0.9, 0.2, 0.1), look: .blackAndWhite, lut: nil, intensity: 1))
        #expect(abs(result.r - result.b) < 0.02)
    }

    @Test func everyLookChangesThePicture() {
        let source = solid(0.7, 0.4, 0.2)
        let original = mean(source)
        for look in Look.allCases where look != .none {
            let result = mean(FrameRenderer.applyLook(source, look: look, lut: nil, intensity: 1))
            let change = abs(result.r - original.r) + abs(result.g - original.g) + abs(result.b - original.b)
            #expect(change > 0.02, "\(look)")
        }
    }

    @Test func lookIntensityMixes() {
        let source = solid(0.9, 0.2, 0.1)
        let half = mean(FrameRenderer.applyLook(source, look: .blackAndWhite, lut: nil, intensity: 0.5))
        let full = mean(FrameRenderer.applyLook(source, look: .blackAndWhite, lut: nil, intensity: 1))
        #expect(half.r > full.r + 0.1 && half.r < 0.9)
        #expect(FrameRenderer.applyLook(source, look: .sepia, lut: nil, intensity: 0) === source)
    }

    private func cube(size: Int, _ map: (Double, Double, Double) -> (Double, Double, Double)) -> String {
        var lines = ["TITLE \"test\"", "LUT_3D_SIZE \(size)"]
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let s = Double(size - 1)
                    let out = map(Double(r) / s, Double(g) / s, Double(b) / s)
                    lines.append("\(out.0) \(out.1) \(out.2)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    @Test func identityLUTKeepsColoursAndInvertingLUTInverts() throws {
        let source = solid(0.8, 0.3, 0.1)
        let identity = try ColorCube.parse(cube(size: 17) { ($0, $1, $2) }, name: "identity")
        let kept = mean(FrameRenderer.applyLook(source, look: .none, lut: identity, intensity: 1))
        #expect(abs(kept.r - 0.8) < 0.02 && abs(kept.g - 0.3) < 0.02 && abs(kept.b - 0.1) < 0.02, "\(kept)")

        let invert = try ColorCube.parse(cube(size: 2) { (1 - $0, 1 - $1, 1 - $2) }, name: "invert")
        let inverted = mean(FrameRenderer.applyLook(source, look: .none, lut: invert, intensity: 1))
        #expect(abs(inverted.r - 0.2) < 0.03 && abs(inverted.g - 0.7) < 0.03 && abs(inverted.b - 0.9) < 0.03, "\(inverted)")
    }

    @Test func badCubeFilesAreRejected() {
        #expect(throws: ColorCube.ParseError.self) { try ColorCube.parse("0 0 0\n1 1 1", name: "x") }
        #expect(throws: ColorCube.ParseError.self) { try ColorCube.parse("LUT_1D_SIZE 2\n0 0 0\n1 1 1", name: "x") }
        #expect(throws: ColorCube.ParseError.self) { try ColorCube.parse("LUT_3D_SIZE 2\n0 0 0", name: "x") }
        #expect(throws: ColorCube.ParseError.self) { try ColorCube.parse("LUT_3D_SIZE 2\nred green blue", name: "x") }
    }

    // MARK: Fades and transitions

    @Test func fadeLevels() {
        #expect(FrameRenderer.fadeLevel(at: 0, duration: 10, fadeIn: 2, fadeOut: 0) == 0)
        #expect(FrameRenderer.fadeLevel(at: 1, duration: 10, fadeIn: 2, fadeOut: 0) == 0.5)
        #expect(FrameRenderer.fadeLevel(at: 5, duration: 10, fadeIn: 2, fadeOut: 2) == 1)
        #expect(FrameRenderer.fadeLevel(at: 9.5, duration: 10, fadeIn: 0, fadeOut: 2) == 0.25)
        #expect(FrameRenderer.fadeLevel(at: 1, duration: 2, fadeIn: 5, fadeOut: 0) == 1, "fades are limited to half the clip")
    }

    @Test func processAppliesTheFadeOnTheTimeline() {
        var video = VideoSettings()
        video.fadeIn = 2
        let clip = ClipRender(sourceTransform: .identity, video: video, timelineStart: 10, timelineDuration: 5)
        let size = CGSize(width: 200, height: 100)
        #expect(mean(FrameRenderer.process(solid(1, 1, 1), clip: clip, renderSize: size, time: 10)).r < 0.01)
        let half = mean(FrameRenderer.process(solid(1, 1, 1), clip: clip, renderSize: size, time: 11)).r
        #expect(half > 0.4 && half < 0.8, "half the light (\(half), sRGB-encoded)")
        #expect(mean(FrameRenderer.process(solid(1, 1, 1), clip: clip, renderSize: size, time: 13)).r > 0.99)
    }

    @Test func crossDissolveMixesAndDipToBlackGoesThroughBlack() {
        let white = solid(1, 1, 1), red = solid(1, 0, 0)
        let mid = mean(FrameRenderer.transition(from: white, to: red, kind: .crossDissolve, progress: 0.5))
        #expect(mid.r > 0.99 && mid.g > 0.3 && mid.g < 0.8, "\(mid)")
        #expect(mean(FrameRenderer.transition(from: white, to: red, kind: .crossDissolve, progress: 1)).g < 0.01)

        #expect(mean(FrameRenderer.transition(from: white, to: red, kind: .dipToBlack, progress: 0.5)).r < 0.01)
        let early = mean(FrameRenderer.transition(from: white, to: red, kind: .dipToBlack, progress: 0.25))
        #expect(early.g > 0.2, "still the outgoing white picture")
        let late = mean(FrameRenderer.transition(from: white, to: red, kind: .dipToBlack, progress: 0.75))
        #expect(late.r > 0.2 && late.g < 0.01, "already the incoming red picture")
    }

    // MARK: Titles

    @Test func titleOpacityFadesInAndOut() {
        let title = TitleOverlay(text: "Hi", start: 2, duration: 2)
        #expect(title.opacity(at: 1.9) == 0)
        #expect(abs(title.opacity(at: 2.15) - 0.5) < 1e-9)
        #expect(title.opacity(at: 3) == 1)
        #expect(title.opacity(at: 4) == 0)
    }

    @Test func titleIsDrawnOnlyInItsRegion() throws {
        let size = CGSize(width: 640, height: 360)
        var title = TitleOverlay(text: "Hello World", start: 0, duration: 3)
        title.position = .bottom
        title.showsBackground = false
        let picture = try #require(FrameRenderer.renderTitle(title, renderSize: size))
        #expect(picture.extent.height < size.height / 3)
        #expect(FrameRenderer.renderTitle(TitleOverlay(text: "  ", start: 0), renderSize: size) == nil)

        let black = solid(0, 0, 0, size)
        let result = FrameRenderer.overlay([title], on: black, renderSize: size, time: 1) { _ in picture }
        #expect(mean(result, in: CGRect(x: 0, y: 0, width: 640, height: 120)).r > 0.005, "white text at the bottom")
        #expect(mean(result, in: CGRect(x: 0, y: 200, width: 640, height: 160)).r == 0, "nothing at the top")

        let before = FrameRenderer.overlay([title], on: black, renderSize: size, time: 3.5) { _ in picture }
        #expect(mean(before).r == 0, "not shown after it ends")
    }

    @Test func titlePositions() {
        let render = CGSize(width: 1000, height: 500), box = CGSize(width: 200, height: 50)
        var title = TitleOverlay(text: "x", start: 0)
        title.position = .top
        #expect(FrameRenderer.titleOrigin(title, size: box, renderSize: render).y > 400)
        title.position = .center
        #expect(FrameRenderer.titleOrigin(title, size: box, renderSize: render) == CGPoint(x: 400, y: 225))
        title.position = .bottom
        #expect(FrameRenderer.titleOrigin(title, size: box, renderSize: render).y < 50)
        title.position = .lowerThird
        #expect(FrameRenderer.titleOrigin(title, size: box, renderSize: render).x < 100)
    }
}
