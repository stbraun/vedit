import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Testing
@testable import VEdit

struct TitleGraphicsTests {
    let renderSize = CGSize(width: 1280, height: 720)

    private func title(_ text: String = "Ada Lovelace") -> TitleOverlay {
        TitleOverlay(text: text, start: 0, duration: 4)
    }

    /// Mean alpha and colour (0...1) of `image` inside `rect`.
    private func average(_ image: CIImage, in rect: CGRect) -> (r: Double, g: Double, b: Double, a: Double) {
        var pixel = [Float](repeating: 0, count: 4)
        let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: rect)])!
        CIContext().render(filter.outputImage!, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBAf, colorSpace: nil)
        return (Double(pixel[0]), Double(pixel[1]), Double(pixel[2]), Double(pixel[3]))
    }

    @Test func stylesChangeTheLayout() throws {
        var plain = title()
        plain.subtitle = "Mathematician"
        let plainImage = try #require(FrameRenderer.renderTitle(plain, renderSize: renderSize))
        var lower = plain
        lower.style = .lowerThird
        let lowerImage = try #require(FrameRenderer.renderTitle(lower, renderSize: renderSize))
        #expect(lowerImage.extent.width > plainImage.extent.width, "the bar and gap add width")
        // The accent bar at the left edge is blue.
        let bar = average(lowerImage, in: CGRect(x: 0, y: 0, width: 4, height: lowerImage.extent.height))
        #expect(bar.b > 0.8 && bar.r < 0.3)

        var banner = plain
        banner.style = .banner
        let bannerImage = try #require(FrameRenderer.renderTitle(banner, renderSize: renderSize))
        #expect(bannerImage.extent.width == renderSize.width)
        #expect(FrameRenderer.titleOrigin(banner, size: bannerImage.extent.size, renderSize: renderSize).x == 0)

        var noSubtitle = plain
        noSubtitle.subtitle = nil
        let single = try #require(FrameRenderer.renderTitle(noSubtitle, renderSize: renderSize))
        #expect(single.extent.height < plainImage.extent.height, "the second line adds height")
    }

    @Test func typewriterRevealsTextAndKeepsItsBox() throws {
        var typed = title("Hello")
        typed.subtitle = "World"
        #expect(FrameRenderer.typed(typed, progress: 0.3).text == "Hel")
        #expect(FrameRenderer.typed(typed, progress: 0.3).subtitle == nil)
        #expect(FrameRenderer.typed(typed, progress: 0.8).subtitle == "Wor")
        let full = try #require(FrameRenderer.renderTitle(typed, renderSize: renderSize))
        let partial = try #require(FrameRenderer.renderTitle(FrameRenderer.typed(typed, progress: 0.3), renderSize: renderSize))
        #expect(partial.extent == full.extent)
    }

    @Test func shapesAreDrawnWhereTheyArePlaced() throws {
        var shape = TitleOverlay(text: "", start: 0, duration: 3)
        shape.shape = ShapeGraphic(kind: .ellipse, centerX: 0.25, centerY: 0.25, width: 0.2, height: 0.2, isFilled: true)
        shape.red = 1; shape.green = 0; shape.blue = 0
        shape.fadeIn = 0
        let background = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: renderSize))
        let frame = FrameRenderer.overlay([shape], on: background, renderSize: renderSize, time: 1) {
            FrameRenderer.renderTitle($0, renderSize: renderSize)
        }
        // Centre at 25 % from the left and top (Core Image: y from the bottom).
        let center = average(frame, in: CGRect(x: 320 - 10, y: 540 - 10, width: 20, height: 20))
        #expect(center.r > 0.9 && center.g < 0.1)
        let elsewhere = average(frame, in: CGRect(x: 900, y: 200, width: 20, height: 20))
        #expect(elsewhere.r < 0.05)
        #expect(shape.displayName == "Ellipse")
    }

    @Test func slideAndPopMoveTheTitle() throws {
        var sliding = title()
        sliding.animation = .slideLeft
        sliding.fadeIn = 1
        sliding.showsBackground = true
        let background = CIImage(color: .clear).cropped(to: CGRect(origin: .zero, size: renderSize))
        func leftEdge(_ time: Double) -> CGFloat {
            let frame = FrameRenderer.overlay([sliding], on: background, renderSize: renderSize, time: time) {
                FrameRenderer.renderTitle($0, renderSize: renderSize)
            }
            // The first column, from the left, with something drawn in the middle row.
            for x in stride(from: 0, to: renderSize.width, by: 8) {
                if average(frame, in: CGRect(x: x, y: 40, width: 8, height: 60)).a > 0.05 { return x }
            }
            return renderSize.width
        }
        #expect(leftEdge(0.3) > leftEdge(2) + 100, "still sliding in from the right")
    }

    @Test func titlesWithoutNewFieldsStillDecode() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","text":"Hi","start":1,"duration":2,"position":"bottom","#
            + #""size":0.07,"red":1,"green":1,"blue":1,"showsBackground":true,"fadeIn":0.3,"fadeOut":0.3}"#
        let decoded = try JSONDecoder().decode(TitleOverlay.self, from: Data(old.utf8))
        #expect(decoded.style == nil && decoded.animation == nil && decoded.shape == nil)

        var title = title()
        title.style = .lowerThird
        title.subtitle = "Role"
        title.shape = ShapeGraphic(kind: .arrow)
        title.layoutText = .init(text: "not saved")
        let round = try JSONDecoder().decode(TitleOverlay.self, from: JSONEncoder().encode(title))
        #expect(round.style == .lowerThird && round.subtitle == "Role" && round.shape?.kind == .arrow)
        #expect(round.layoutText == nil)
    }

    @Test func templatesSetStyleAndAnimation() {
        var title = title()
        TitleOverlay.Template.lowerThird.apply(to: &title)
        #expect(title.style == .lowerThird && title.animation == .slideLeft && title.subtitle != nil)
        TitleOverlay.Template.typewriter.apply(to: &title)
        #expect(title.animation == .typewriter && title.fadeIn >= 1.5)
    }
}

struct PictureFinishTests {
    let extent = CGRect(x: 0, y: 0, width: 320, height: 180)

    private func stats(_ image: CIImage, _ rect: CGRect) -> (mean: Double, variance: Double) {
        var data = [Float](repeating: 0, count: Int(rect.width * rect.height) * 4)
        CIContext().render(image, toBitmap: &data, rowBytes: Int(rect.width) * 16, bounds: rect, format: .RGBAf,
                           colorSpace: nil)
        let values = stride(from: 0, to: data.count, by: 4).map { Double(data[$0]) }
        let mean = values.reduce(0, +) / Double(values.count)
        return (mean, values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count))
    }

    @Test func vignetteDarkensTheCorners() {
        let grey = CIImage(color: CIColor(red: 0.6, green: 0.6, blue: 0.6)).cropped(to: extent)
        let result = FrameRenderer.sharpenAndVignette(grey, PictureFinish(vignette: 1))
        #expect(result.extent == extent)
        let corner = stats(result, CGRect(x: 0, y: 0, width: 16, height: 16)).mean
        let center = stats(result, CGRect(x: 152, y: 82, width: 16, height: 16)).mean
        #expect(corner < center - 0.1, "corner \(corner), centre \(center)")
    }

    @Test func denoiseSmoothsAndSharpenAddsContrast() {
        let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!.cropped(to: extent)
        let rect = CGRect(x: 40, y: 40, width: 64, height: 64)
        // Flat grey with faint grain: what noise reduction is for.
        var generator = SystemRandomNumberGenerator()
        var pixels = [Float](repeating: 1, count: Int(extent.width * extent.height) * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let grey = 0.5 + Float.random(in: -0.04...0.04, using: &generator)
            pixels[index] = grey; pixels[index + 1] = grey; pixels[index + 2] = grey
        }
        let grain = CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: Int(extent.width) * 16,
                            size: extent.size, format: .RGBAf, colorSpace: nil)
        let before = stats(grain, rect).variance
        let smoothed = stats(FrameRenderer.denoise(grain, PictureFinish(denoise: 1)), rect).variance
        #expect(smoothed < before * 0.7, "variance \(before) → \(smoothed)")

        let soft = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputImageKey: noise.clampedToExtent(), kCIInputRadiusKey: 2])!
            .outputImage!.cropped(to: extent)
        let sharpened = stats(FrameRenderer.sharpenAndVignette(soft, PictureFinish(sharpen: 1)), rect).variance
        #expect(sharpened > stats(soft, rect).variance)
    }
}
