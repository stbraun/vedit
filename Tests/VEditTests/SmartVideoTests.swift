import AVFoundation
import CoreImage
import Testing
@testable import VEdit

struct PrivacyBlurTests {
    private static let context = CIContext()

    private func pixels(_ image: CIImage) -> [UInt8] {
        let extent = image.extent
        var data = [UInt8](repeating: 0, count: Int(extent.width * extent.height) * 4)
        Self.context.render(image, toBitmap: &data, rowBytes: Int(extent.width) * 4, bounds: extent, format: .RGBA8,
                            colorSpace: CGColorSpaceCreateDeviceRGB())
        return data
    }

    /// 200×100 vertical stripes, 4 px wide.
    private var stripes: CIImage {
        let stripe = CIFilter.stripesGenerator()
        stripe.width = 4
        stripe.color0 = .black
        stripe.color1 = .white
        return stripe.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 200, height: 100))
    }

    /// How much neighbouring pixels in a row differ, in a rectangle (top-left origin, pixels).
    private func detail(_ data: [UInt8], x: Range<Int>, y: Range<Int>, width: Int = 200) -> Double {
        var sum = 0, count = 0
        for row in y {
            for column in x.dropLast() {
                sum += abs(Int(data[(row * width + column) * 4]) - Int(data[(row * width + column + 1) * 4]))
                count += 1
            }
        }
        return Double(sum) / Double(max(count, 1))
    }

    @Test(arguments: [PrivacyBlur.Style.blur, .pixelate])
    func regionIsHiddenTheRestStays(_ style: PrivacyBlur.Style) {
        var blur = PrivacyBlur(style: style, strength: 1)
        blur.regions = [PrivacyBlur.Region(x: 0, y: 0, width: 0.5, height: 1)]
        let result = pixels(FrameRenderer.applyPrivacyBlur(stripes, blur))
        let original = pixels(stripes)
        #expect(detail(original, x: 10..<90, y: 20..<80) > 50)
        #expect(detail(result, x: 10..<90, y: 20..<80) < 15, "left half hidden")
        #expect(abs(detail(result, x: 110..<190, y: 20..<80) - detail(original, x: 110..<190, y: 20..<80)) < 1, "right half untouched")
    }

    @Test func noFacesNoChange() {
        #expect(FrameRenderer.faceRectangles(in: stripes).isEmpty)
        let blur = PrivacyBlur(blursFaces: true)
        #expect(pixels(FrameRenderer.applyPrivacyBlur(stripes, blur)) == pixels(stripes))
    }

    @Test func backgroundWithoutPeopleBecomesTransparent() {
        let image = CIImage(color: CIColor(red: 0.3, green: 0.5, blue: 0.7)).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 240))
        let data = pixels(FrameRenderer.removeBackground(image))
        let alpha = stride(from: 3, to: data.count, by: 4).map { Int(data[$0]) }
        #expect(Double(alpha.reduce(0, +)) / Double(alpha.count) < 30, "nobody in the picture: mostly transparent")
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct SceneDetectionTests {
    @Test func findsTheCutBetweenJoinedMovies() async throws {
        // sample (moving test pattern, 10 s) then sample-b (colour bars, 4 s), joined without re-encoding.
        let joined = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: joined) }
        let source = EditorProject()
        await source.open(urls: [Fixtures.sample, Fixtures.sampleB])
        try await Exporter.export(source.snapshot, preset: .passthrough, to: joined)

        let project = EditorProject()
        await project.open(urls: [joined])
        let clip = try #require(project.clips.first)
        let cuts = try await SceneDetector.cuts(in: clip.asset, range: clip.sourceRange)
        #expect(cuts.count == 1)
        #expect(abs((cuts.first ?? 0) - 10) < 0.1, "\(cuts)")

        #expect(await project.splitAtSceneCuts(clip.id) == 1)
        #expect(project.clips.count == 2)
        #expect(abs(project.clips[0].sourceRange.duration.seconds - 10) < 0.1)
        project.undo()
        #expect(project.clips.count == 1)
    }

    @Test func movingPictureWithoutCutsHasNone() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let clip = try #require(project.clips.first)
        #expect(try await SceneDetector.cuts(in: clip.asset, range: clip.sourceRange).isEmpty)
        #expect(await project.splitAtSceneCuts(clip.id) == 0)
    }
}
