import CoreMedia
import Testing
@testable import VEdit

struct OutputSizeTests {
    @Test func roundsToEvenDimensions() {
        #expect(OutputSize(CGSize(width: 1279, height: 721)) == OutputSize(width: 1280, height: 722))
        #expect(OutputSize(width: 853, height: 480).width == 854)
    }

    @Test func frameRateLabels() {
        #expect(OutputFormat.frameRateLabel(30) == "30")
        #expect(OutputFormat.frameRateLabel(29.97003) == "29.97")
        #expect(OutputFormat.frameRateLabel(23.976) == "23.976")
    }

    @Test func frameDurations() {
        #expect(Timecode.frameDuration(fps: 25) == CMTime(value: 1, timescale: 25))
        #expect(Timecode.frameDuration(fps: 29.97) == CMTime(value: 1001, timescale: 30000))
        #expect(Timecode.frameDuration(fps: 23.976) == CMTime(value: 1001, timescale: 24000))
        #expect(Timecode.frameDuration(fps: 59.94) == CMTime(value: 1001, timescale: 60000))
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct OutputFormatTests {
    private func clips(_ urls: URL...) async throws -> [Clip] {
        var result: [Clip] = []
        for url in urls { result.append(try await Clip.load(from: url)) }
        return result
    }

    @Test func automaticUsesLargestClip() async throws {
        let format = OutputFormat.automatic(for: try await clips(Fixtures.sampleSmall, Fixtures.sample))
        #expect(format == OutputFormat(size: OutputSize(width: 1280, height: 720), frameRate: 30))
    }

    @Test func resolvePrefersExplicitChoices() async throws {
        let all = try await clips(Fixtures.sampleSmall, Fixtures.sample)
        let resolved = OutputFormat.resolve(for: all, size: OutputSize(width: 1920, height: 1080), frameRate: nil)
        #expect(resolved == OutputFormat(size: OutputSize(width: 1920, height: 1080), frameRate: 30))
    }

    @Test func sizeOptionsMergeClipAndStandardSizes() async throws {
        let options = OutputFormat.sizeOptions(for: try await clips(Fixtures.sample, Fixtures.sampleB, Fixtures.sampleSmall))
        #expect(options.map(\.size.label) == ["3840×2160", "1920×1080", "1280×720", "854×480", "640×480"])
        #expect(options[2].label == "1280×720 – 720p, sample.mov, sample-b.mov")
        #expect(options[4].label == "640×480 – sample-small.mov")
    }

    @Test func frameRateOptionsIncludeClipRates() async throws {
        let options = OutputFormat.frameRateOptions(for: try await clips(Fixtures.sample, Fixtures.sampleSmall))
        #expect(options.map(\.frameRate) == [23.976, 24, 25, 29.97, 30, 50, 59.94, 60])
        #expect(options.first { $0.frameRate == 25 }?.label == "25 fps – sample-small.mov")
    }

    @Test func projectFormatFollowsClipsUntilChosen() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sampleSmall])
        #expect(project.outputFormat.size == OutputSize(width: 640, height: 480))

        await project.add(urls: [Fixtures.sample])
        #expect(project.outputFormat.size == OutputSize(width: 1280, height: 720), "automatic follows the largest clip")

        project.outputSize = OutputSize(width: 1920, height: 1080)
        project.outputFrameRate = 60
        let key = project.sequenceKey
        #expect(key.format == OutputFormat(size: OutputSize(width: 1920, height: 1080), frameRate: 60))

        await project.open(urls: [Fixtures.sampleB])
        #expect(project.outputSize == nil && project.outputFrameRate == nil, "a new project starts automatic")
    }
}
