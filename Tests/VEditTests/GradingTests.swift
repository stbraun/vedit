import CoreImage
import Testing
@testable import VEdit

struct GradingTests {
    private static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.itur_709)!])

    private func mean(_ image: CIImage) -> [Double] {
        let filter = CIFilter.areaAverage()
        filter.inputImage = image
        filter.extent = image.extent
        var pixel = [Float](repeating: 0, count: 4)
        Self.context.render(filter.outputImage!, toBitmap: &pixel, rowBytes: 16,
                            bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf,
                            colorSpace: CGColorSpace(name: CGColorSpace.itur_709))
        return pixel.prefix(3).map(Double.init)
    }

    private func solid(_ v: Double) -> CIImage {
        CIImage(color: CIColor(red: v, green: v, blue: v, colorSpace: CGColorSpace(name: CGColorSpace.itur_709)!)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
    }

    @Test func curveInterpolatesWithoutOvershoot() {
        #expect(Curve().value(at: 0.3) == 0.3)
        var curve = Curve()
        curve.add(.init(x: 0.25, y: 0.15))
        curve.add(.init(x: 0.75, y: 0.85))
        #expect(curve.points.count == 4)
        #expect(abs(curve.value(at: 0.25) - 0.15) < 1e-9 && abs(curve.value(at: 0.5) - 0.5) < 1e-9)
        let samples = stride(from: 0.0, through: 1.0, by: 0.01).map(curve.value(at:))
        #expect(zip(samples, samples.dropFirst()).allSatisfy { $0 <= $1 + 1e-12 }, "stays monotone")
        #expect(samples.allSatisfy { (0...1).contains($0) })
        curve.move(1, to: .init(x: 0.9, y: 0.2))
        #expect(curve.points[1].x < curve.points[2].x, "a point can't pass its neighbour")
        curve.remove(0)
        #expect(curve.points.count == 4, "end points stay")
        curve.remove(1)
        #expect(curve.points.count == 3)
    }

    @Test func wheelPuckRoundTrips() {
        for angle in stride(from: -3.0, through: 3.0, by: 0.5) {
            let o = ColorGrade.Wheel.offsets(angle: angle, distance: 0.6)
            #expect(abs(o.red + o.green + o.blue) < 1e-9, "luminance-neutral")
            let wheel = ColorGrade.Wheel(red: o.red, green: o.green, blue: o.blue)
            #expect(abs(wheel.puck.distance - 0.6) < 1e-9)
            #expect(abs(cos(wheel.puck.angle - angle) - 1) < 1e-9)
        }
    }

    @Test func liftGammaGainMoveTheRightTones() {
        var grade = ColorGrade()
        #expect(grade.apply(0.4, channel: 0) == 0.4)
        grade.lift.master = 0.4
        #expect(grade.apply(0, channel: 1) > 0.05, "lift raises black")
        #expect(abs(grade.apply(1, channel: 1) - 1) < 1e-9, "and leaves white")
        grade = ColorGrade()
        grade.gain.master = -0.4
        #expect(grade.apply(0, channel: 1) == 0 && grade.apply(1, channel: 1) < 0.85)
        grade = ColorGrade()
        grade.gamma.master = 0.5
        #expect(grade.apply(0.5, channel: 2) > 0.55 && grade.apply(0, channel: 2) == 0 && grade.apply(1, channel: 2) == 1)
    }

    @Test func gradeIsRendered() {
        let grey = solid(0.5)
        #expect(abs(mean(FrameRenderer.applyGrade(grey, ColorGrade()))[0] - 0.5) < 0.01, "neutral grade")
        var grade = ColorGrade()
        let warm = ColorGrade.Wheel.offsets(angle: 0, distance: 1)
        grade.gain = ColorGrade.Wheel(red: warm.red, green: warm.green, blue: warm.blue)
        let rgb = mean(FrameRenderer.applyGrade(grey, grade))
        #expect(rgb[0] > 0.6 && rgb[1] < 0.5 && rgb[2] < 0.5, "\(rgb)")

        var curved = ColorGrade()
        curved.curves.blue.add(.init(x: 0.5, y: 0.8))
        let blue = mean(FrameRenderer.applyGrade(grey, curved))
        #expect(abs(blue[0] - 0.5) < 0.02 && abs(blue[2] - 0.8) < 0.02, "\(blue)")
    }
}

struct ScopeTests {
    @Test func histogramWaveformAndVectorscope() throws {
        // Left half black, right half white, 4×2 pixels.
        let pixels: [UInt8] = [0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255, 255, 255, 255, 255, 255,
                               0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255, 255, 255, 255, 255, 255]
        let data = ScopeData(rgba: pixels, width: 4, height: 2)
        #expect(data.luma[0] == 4 && data.luma[255] == 4)
        #expect(data.red[255] == 4 && data.blue[0] == 4)
        #expect(data.waveform[0 * ScopeData.levels + 0] == 2, "column 0 is black")
        #expect(data.waveform[3 * ScopeData.levels + 255] == 2, "column 3 is white")
        let center = ScopeData.vectorSize / 2
        #expect(data.vectorscope[center * ScopeData.vectorSize + center] == 8, "grey sits in the centre")
        #expect(data.waveformImage()?.height == ScopeData.levels)
        #expect(data.vectorscopeImage()?.width == ScopeData.vectorSize)
    }

    @Test func saturatedRedLandsOnItsTarget() throws {
        let red = CIImage(color: CIColor(red: 0.75, green: 0, blue: 0, colorSpace: CGColorSpace(name: CGColorSpace.itur_709)!)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 320, height: 180))
        let data = try #require(ScopeMonitor.analyze(red))
        let size = ScopeData.vectorSize
        let hottest = try #require(data.vectorscope.indices.max { data.vectorscope[$0] < data.vectorscope[$1] })
        let expected = ScopeData.vectorPosition(red: 0.75, green: 0, blue: 0)
        #expect(abs(Double(hottest % size) / Double(size) - expected.x) < 0.03)
        #expect(abs(Double(hottest / size) / Double(size) - expected.y) < 0.03)
        let level = try #require(data.luma.indices.max { data.luma[$0] < data.luma[$1] })
        #expect(abs(Double(level) / 255 - 0.2126 * 0.75) < 0.02)
    }
}
