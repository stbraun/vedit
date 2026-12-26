import AVFoundation
import Testing
@testable import VEdit

struct KeyframeModelTests {
    @Test func pictureAnimationInterpolates() {
        var a = PictureKeyframe(time: 1)
        a.color.exposure = -1
        var b = PictureKeyframe(time: 3)
        b.color.exposure = 1
        b.framing = Motion.Framing(zoom: 2, centerX: 0.5, centerY: 0.5)
        var animation = PictureAnimation([b, a])
        #expect(animation.keyframes.map(\.time) == [1, 3])
        #expect(animation.values(at: 0).color.exposure == -1)
        #expect(abs(animation.values(at: 2).color.exposure) < 1e-9)
        #expect(abs(animation.values(at: 2).framing.zoom - 2.0.squareRoot()) < 1e-9, "zoom is geometric")
        #expect(animation.values(at: 5).color.exposure == 1)

        // Editing between keyframes adds one with the values seen there.
        animation.update(at: 2, tolerance: 0.01) { $0.color.saturation = 0 }
        #expect(animation.keyframes.count == 3)
        #expect(animation.keyframes[1].color.saturation == 0 && abs(animation.keyframes[1].color.exposure) < 1e-9)
        animation.update(at: 2.005, tolerance: 0.01) { $0.color.tint = 10 }
        #expect(animation.keyframes.count == 3 && animation.keyframes[1].color.tint == 10)
        animation.remove(at: 1)
        #expect(animation.keyframes.count == 2)
    }

    @Test func volumeKeyframesInterpolateInDecibels() {
        var audio = AudioSettings()
        #expect(audio.keyframeGainDB(at: 3) == 0)
        audio.setVolumeKeyframe(at: 4, gainDB: -20, tolerance: 0.01)
        audio.setVolumeKeyframe(at: 2, gainDB: 0, tolerance: 0.01)
        #expect(audio.volumeKeyframes?.map(\.time) == [2, 4])
        #expect(audio.keyframeGainDB(at: 3) == -10)
        #expect(audio.keyframeGainDB(at: 9) == -20)
        audio.setVolumeKeyframe(at: 4.005, gainDB: 99, tolerance: 0.01)
        #expect(audio.volumeKeyframes?.count == 2 && audio.volumeKeyframes?[1].gainDB == VolumeKeyframe.range.upperBound)
        audio.removeVolumeKeyframe(at: 0)
        audio.removeVolumeKeyframe(at: 0)
        #expect(audio.volumeKeyframes == nil)
        #expect(audio.isNeutral)
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct KeyframeRenderTests {
    private func t(_ seconds: Double) -> CMTime { Timecode.time(seconds: seconds) }

    private func brightness(_ image: CGImage) -> Double {
        var data = [UInt8](repeating: 0, count: 32 * 18 * 4)
        data.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: 32, height: 18, bitsPerComponent: 8, bytesPerRow: 128,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 18))
        }
        return Double(data.enumerated().filter { $0.offset % 4 != 3 }.reduce(0) { $0 + Int($1.element) }) / Double(32 * 18 * 3)
    }

    @Test func exposureFollowsKeyframes() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let id = try #require(project.clips.first?.id)
        let plain = brightness(try await FrameExporter.image(of: project.snapshot, format: project.outputFormat, at: t(5)))
        var dark = PictureKeyframe(time: 2)
        dark.color.exposure = -2
        let bright = PictureKeyframe(time: 8)
        project.updateVideo(of: id, undoName: "Keyframes") { $0.animation = PictureAnimation([dark, bright]) }
        #expect(project.hasVideoChanges)

        let start = brightness(try await FrameExporter.image(of: project.snapshot, format: project.outputFormat, at: t(1)))
        let middle = brightness(try await FrameExporter.image(of: project.snapshot, format: project.outputFormat, at: t(5)))
        let end = brightness(try await FrameExporter.image(of: project.snapshot, format: project.outputFormat, at: t(9)))
        #expect(start < plain * 0.7, "held at -2 EV before the first keyframe: \(start) vs \(plain)")
        #expect(middle > start && middle < plain, "halfway: \(middle)")
        #expect(abs(end - plain) < 3, "back to normal: \(end) vs \(plain)")

        // Keyframes are in media time: trimming the start doesn't move them.
        let clip = project.clips[0]
        project.trim(id, to: clip.range(clip.sourceRange, withStart: t(2)))
        let trimmed = brightness(try await FrameExporter.image(of: project.snapshot, format: project.outputFormat, at: t(0.05)))
        #expect(abs(trimmed - start) < 3, "the frame at 2 s is still dark: \(trimmed)")
    }

    @Test func volumeKeyframesShapeTheMix() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let id = try #require(project.clips.first?.id)
        project.updateAudio(of: id, undoName: "Volume") { audio in
            audio.setVolumeKeyframe(at: 2, gainDB: 0, tolerance: 0.01)
            audio.setVolumeKeyframe(at: 6, gainDB: -20, tolerance: 0.01)
        }
        #expect(project.hasAudioChanges)
        let sequence = try await SequenceBuilder.build(project.snapshot, format: project.outputFormat)
        let mix = AudioMixBuilder.build(for: sequence, project: project.snapshot, analyses: project.analyses)
        let track = sequence.placements[0].audioTrackID
        func volume(_ seconds: Double) -> Double? {
            guard let input = mix?.inputParameters.first(where: { $0.trackID == track }) else { return nil }
            var start: Float = 0, end: Float = 0
            var range = CMTimeRange.zero
            guard input.getVolumeRamp(for: t(seconds), startVolume: &start, endVolume: &end, timeRange: &range) else { return nil }
            let fraction = (seconds - range.start.seconds) / max(range.duration.seconds, 1e-9)
            return Double(start) + (Double(end) - Double(start)) * fraction
        }
        #expect(abs((volume(1) ?? 0) - 1) < 0.01)
        #expect(abs((volume(4) ?? 0) - 0.316) < 0.02, "-10 dB halfway")
        #expect(abs((volume(8) ?? 0) - 0.1) < 0.01, "-20 dB after the last keyframe")
    }
}
