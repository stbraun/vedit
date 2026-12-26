import AVFoundation
import Testing
@testable import VEdit

struct SpeedRampMathTests {
    @Test func constantRampIsPlainSpeed() {
        let ramp = SpeedRamp(speed: 2)
        #expect(abs(ramp.timelineDuration(forSource: 10) - 5) < 1e-9)
        #expect(abs(ramp.sourceFraction(atTimelineOffset: 2.5, duration: 10) - 0.5) < 1e-9)
    }

    @Test func linearRampHasTheExactDuration() {
        let ramp = SpeedRamp(.speedUp)  // 0.5× → 3×
        let expected = log(6) / 2.5 * 10
        #expect(abs(ramp.timelineDuration(forSource: 10) - expected) < 1e-9)
        #expect(abs(ramp.speed(at: 0.5) - 1.75) < 1e-9)
    }

    @Test func mappingRoundTrips() {
        for preset in SpeedRamp.Preset.allCases {
            let ramp = SpeedRamp(preset)
            for u in stride(from: 0.0, through: 1.0, by: 0.05) {
                let t = ramp.timelineOffset(atSourceFraction: u, duration: 8)
                #expect(abs(ramp.sourceFraction(atTimelineOffset: t, duration: 8) - u) < 1e-6, "\(preset) at \(u)")
            }
        }
    }

    @Test func slicesAddUpToTheWhole() {
        let ramp = SpeedRamp(.slowMiddle)
        let whole = ramp.timelineDuration(forSource: 10)
        let left = ramp.slice(0...0.45).timelineDuration(forSource: 4.5)
        let right = ramp.slice(0.45...1).timelineDuration(forSource: 5.5)
        #expect(abs(left + right - whole) < 1e-6)
    }

    @Test func editingKeepsPointsInOrder() {
        var ramp = SpeedRamp()
        let index = ramp.add(.init(position: 0.5, speed: 0.25))
        ramp.move(index, to: .init(position: 2, speed: 10))
        #expect(ramp.points[index].position < 1 && ramp.points[index].speed == 4)
        ramp.move(0, to: .init(position: 0.4, speed: 1))
        #expect(ramp.points[0].position == 0)
        ramp.remove(0)
        #expect(ramp.points.count == 3)
        ramp.remove(1)
        #expect(ramp.points.count == 2)
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct SpeedRampProjectTests {
    @Test func rampChangesTheTimelineAndComposition() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB])
        let clip = try #require(project.clips.first)
        project.updateClip(clip.id, undoName: "Speed Ramp") { $0.speedRamp = SpeedRamp(.speedUp) }
        let ramped = try #require(project.clips.first)
        let expected = log(6) / 2.5 * 10
        #expect(abs(ramped.timelineDuration.seconds - expected) < 0.01)
        #expect(abs(project.totalDuration.seconds - (expected + 4)) < 0.01)
        #expect(project.hasVideoChanges && project.hasAudioChanges)

        let sequence = try await SequenceBuilder.build(project.snapshot)
        #expect(abs(sequence.composition.duration.seconds - (expected + 4)) < 0.05)
        // Halfway through the source plays where the ramp says.
        let segment = try #require(project.segments.first)
        let t = SpeedRamp(.speedUp).timelineOffset(atSourceFraction: 0.5, duration: 10)
        #expect(abs(segment.sourceTime(at: Timecode.time(seconds: t)).seconds - 5) < 0.01)
        #expect(abs(segment.timelineTime(forSource: 5) - t) < 0.01)

        // Splitting keeps the length.
        #expect(project.split(at: Timecode.time(seconds: t)))
        #expect(abs(project.totalDuration.seconds - (expected + 4)) < 0.05)
        #expect(project.clips[0].speedRamp != nil && project.clips[1].speedRamp != nil)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ramp-\(UUID().uuidString).veditproj")
        defer { try? FileManager.default.removeItem(at: url) }
        try project.save(to: url)
        let reopened = EditorProject()
        await reopened.openProject(at: url)
        #expect(reopened.clips.map(\.speedRamp) == project.clips.map(\.speedRamp))
    }

    @Test func rampedClipExports() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sampleB])
        let clip = try #require(project.clips.first)
        project.updateClip(clip.id, undoName: nil) { $0.speedRamp = SpeedRamp(.slowMiddle) }
        let output = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: output) }
        try await Exporter.export(project.snapshot, analyses: project.analyses, preset: .h264, to: output)
        let duration = try await AVURLAsset(url: output).load(.duration).seconds
        #expect(abs(duration - project.totalDuration.seconds) < 0.1, "\(duration) vs \(project.totalDuration.seconds)")
    }
}
