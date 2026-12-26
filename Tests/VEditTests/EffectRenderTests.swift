import CoreImage
import Testing
@testable import VEdit

/// Green screen, Ken Burns and overlay keyframes on synthetic pictures; no movies needed.
struct EffectRenderTests {
    private static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])

    private struct RGBA { var r, g, b, a: Double }

    private func mean(_ image: CIImage, in rect: CGRect? = nil) -> RGBA {
        let filter = CIFilter.areaAverage()
        filter.inputImage = image
        filter.extent = rect ?? image.extent
        var pixel = [Float](repeating: 0, count: 4)
        Self.context.render(filter.outputImage!, toBitmap: &pixel, rowBytes: 16,
                            bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf,
                            colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return RGBA(r: Double(pixel[0]), g: Double(pixel[1]), b: Double(pixel[2]), a: Double(pixel[3]))
    }

    private func solid(_ r: Double, _ g: Double, _ b: Double, _ size: CGSize = CGSize(width: 200, height: 100)) -> CIImage {
        CIImage(color: CIColor(red: r, green: g, blue: b, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    /// 200×100 in quadrants (as seen, top first): red | green / blue | white.
    private var quadrants: CIImage {
        let q = CGSize(width: 100, height: 50)
        return solid(1, 0, 0, q).transformed(by: CGAffineTransform(translationX: 0, y: 50))
            .composited(over: solid(0, 1, 0, q).transformed(by: CGAffineTransform(translationX: 100, y: 50)))
            .composited(over: solid(0, 0, 1, q))
            .composited(over: solid(1, 1, 1, q).transformed(by: CGAffineTransform(translationX: 100, y: 0)))
    }

    // MARK: Chroma key

    @Test func greenScreenBecomesTransparentOtherColoursStay() {
        let key = ChromaKey()
        #expect(mean(FrameRenderer.applyChromaKey(solid(0.1, 0.8, 0.15), key)).a < 0.02, "green screen")
        #expect(mean(FrameRenderer.applyChromaKey(solid(0.85, 0.6, 0.5), key)).a > 0.98, "skin tone")
        #expect(mean(FrameRenderer.applyChromaKey(solid(0.5, 0.5, 0.5), key)).a > 0.98, "grey")
        #expect(mean(FrameRenderer.applyChromaKey(solid(0.1, 0.2, 0.9), key)).a > 0.98, "blue stays with a green key")
        let blueKey = ChromaKey(color: .blue)
        #expect(mean(FrameRenderer.applyChromaKey(solid(0.1, 0.2, 0.9), blueKey)).a < 0.02, "blue screen")
    }

    @Test func spillSuppressionTakesGreenOutOfEdges() {
        // A light grey with a green cast (spill on a shirt) keeps its alpha but loses the cast.
        let spill = solid(0.7, 0.78, 0.68)
        var key = ChromaKey()
        key.spillSuppression = 1
        let keyed = mean(FrameRenderer.applyChromaKey(spill, key))
        #expect(keyed.a > 0.97)
        #expect(keyed.g < 0.73, "green limited to the other channels")
        key.spillSuppression = 0
        #expect(mean(FrameRenderer.applyChromaKey(spill, key)).g > 0.76)
    }

    @Test func keyedOverlayShowsTheVideoBelow() {
        let render = CGSize(width: 200, height: 100)
        var video = VideoSettings()
        video.chromaKey = ChromaKey()
        var layout = OverlayLayout()
        layout.width = 1
        let overlay = OverlayRender(sourceTransform: .identity, video: video, layout: layout, start: 0, duration: 5)
        let picture = try! #require(FrameRenderer.processOverlay(solid(0.1, 0.8, 0.15), overlay: overlay,
                                                                 renderSize: render, time: 1))
        let result = picture.composited(over: solid(1, 0, 0, render))
        let colour = mean(result)
        #expect(colour.r > 0.95 && colour.g < 0.05, "the red video shows through")
    }

    // MARK: Ken Burns

    @Test func framingStaysInsideThePicture() {
        let framing = Motion.Framing(zoom: 2, centerX: 0, centerY: 1).clamped
        #expect(framing.centerX == 0.25 && framing.centerY == 0.75)
        #expect(Motion.Framing(zoom: 0.5).clamped.zoom == 1)
    }

    @Test func motionMovesFromStartToEnd() {
        let motion = Motion(start: Motion.Framing(zoom: 1), end: Motion.Framing(zoom: 2, centerX: 0.25, centerY: 0.25),
                            isSmooth: false)
        #expect(motion.framing(at: 0) == Motion.Framing())
        #expect(motion.framing(at: 1) == Motion.Framing(zoom: 2, centerX: 0.25, centerY: 0.25))
        let middle = motion.framing(at: 0.5)
        #expect(abs(middle.zoom - 2.0.squareRoot()) < 1e-9, "zoom changes geometrically")
        // Eased: slower at the start.
        var smooth = motion
        smooth.isSmooth = true
        #expect(smooth.framing(at: 0.1).zoom < motion.framing(at: 0.1).zoom)
    }

    @Test func zoomedFramingShowsOnlyThatPart() {
        let clip = ClipRender(sourceTransform: .identity,
                              video: VideoSettings(motion: Motion(start: Motion.Framing(zoom: 2, centerX: 0.25, centerY: 0.25),
                                                                  end: Motion.Framing(zoom: 2, centerX: 0.75, centerY: 0.75),
                                                                  isSmooth: false)),
                              timelineStart: 10, timelineDuration: 4)
        let render = CGSize(width: 200, height: 100)
        let start = FrameRenderer.process(quadrants, clip: clip, renderSize: render, time: 10)
        let colourAtStart = mean(start)
        #expect(colourAtStart.r > 0.95 && colourAtStart.g < 0.05 && colourAtStart.b < 0.05, "top left: red fills the frame")
        let end = FrameRenderer.process(quadrants, clip: clip, renderSize: render, time: 14)
        let colourAtEnd = mean(end)
        #expect(colourAtEnd.r > 0.95 && colourAtEnd.g > 0.95 && colourAtEnd.b > 0.95, "bottom right: white")
    }

    @Test func presetsPanInTheirDirection() {
        let left = Motion(.panLeft)
        #expect(left.start.centerX > left.end.centerX)
        #expect(left.start.zoom > 1 && left.start.clamped == left.start)
        let zoomOut = Motion(.zoomOut)
        #expect(zoomOut.start.zoom > zoomOut.end.zoom)
    }

    // MARK: Overlay keyframes

    @Test func keyframesInterpolateAndHold() {
        var layout = OverlayLayout()
        layout.centerX = 0.2
        layout.addKeyframe(at: 0, tolerance: 0.01)
        layout.update(at: 4, tolerance: 0.01) { $0.centerX = 0.8; $0.width = 0.5 }
        #expect(layout.keyframes?.count == 2)
        #expect(layout.values(at: -1).centerX == 0.2)
        #expect(layout.values(at: 2).centerX == 0.5, "halfway (eased curves meet in the middle)")
        #expect(layout.values(at: 1).centerX < 0.35, "eased: slow start")
        #expect(layout.values(at: 9).centerX == 0.8)
        #expect(layout.resolved(at: 4).width == 0.5)

        // Changing a value on an existing keyframe doesn't add one.
        layout.update(at: 4.005, tolerance: 0.01) { $0.opacity = 0.5 }
        #expect(layout.keyframes?.count == 2)
        #expect(layout.opacity(at: 4, duration: 10) == 0.5)
    }

    @Test func withoutKeyframesUpdatesChangeTheFixedValues() {
        var layout = OverlayLayout()
        layout.update(at: 3, tolerance: 0.01) { $0.centerY = 0.9 }
        #expect(layout.keyframes == nil)
        #expect(layout.centerY == 0.9)
    }

    @Test func removingTheLastKeyframeKeepsItsValues() {
        var layout = OverlayLayout()
        layout.addKeyframe(at: 1, tolerance: 0.01)
        layout.update(at: 1, tolerance: 0.01) { $0.width = 0.6 }
        layout.removeKeyframe(at: 0)
        #expect(layout.keyframes == nil)
        #expect(layout.width == 0.6)
    }

    @Test func animatedOverlayMoves() {
        let render = CGSize(width: 200, height: 100)
        var layout = OverlayLayout()
        layout.width = 0.2
        layout.centerX = 0.1
        layout.addKeyframe(at: 0, tolerance: 0.01)
        layout.update(at: 2, tolerance: 0.01) { $0.centerX = 0.9 }
        let overlay = OverlayRender(sourceTransform: .identity, video: VideoSettings(), layout: layout, start: 5, duration: 2)
        let square = solid(1, 1, 1, CGSize(width: 50, height: 50))
        let atStart = try! #require(FrameRenderer.processOverlay(square, overlay: overlay, renderSize: render, time: 5))
        let atEnd = try! #require(FrameRenderer.processOverlay(square, overlay: overlay, renderSize: render, time: 6.99))
        #expect(atStart.extent.midX < 30)
        #expect(atEnd.extent.midX > 170)
    }
}
