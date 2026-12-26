import AVFoundation
import Testing
@testable import VEdit

/// Logos and picture-in-picture over the main video.
@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct OverlayTests {
    private func t(_ seconds: Double) -> CMTime { Timecode.time(seconds: seconds) }

    private func project(_ urls: URL...) async -> EditorProject {
        let project = EditorProject()
        await project.open(urls: urls)
        return project
    }

    // MARK: Frames (128×72 RGBA, row 0 at the top)

    private struct Frame {
        let data: [UInt8]
        static let width = 128, height = 72

        /// RGB (0…255) at a point given as fractions of the frame (0,0 = top left).
        func rgb(_ x: Double, _ y: Double) -> (r: Int, g: Int, b: Int) {
            let px = min(Int(x * Double(Self.width)), Self.width - 1), py = min(Int(y * Double(Self.height)), Self.height - 1)
            let i = (py * Self.width + px) * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }

        func difference(_ other: Frame, x: ClosedRange<Double> = 0...1, y: ClosedRange<Double> = 0...1) -> Double {
            var sum = 0, count = 0
            for py in Int(y.lowerBound * Double(Self.height))..<Int(y.upperBound * Double(Self.height)) {
                for px in Int(x.lowerBound * Double(Self.width))..<Int(x.upperBound * Double(Self.width)) {
                    let i = (py * Self.width + px) * 4
                    for c in 0..<3 { sum += abs(Int(data[i + c]) - Int(other.data[i + c])) }
                    count += 3
                }
            }
            return Double(sum) / Double(max(count, 1))
        }
    }

    private func frame(_ project: EditorProject, at seconds: Double) async throws -> Frame {
        let sequence = try await SequenceBuilder.build(project.snapshot)
        return try await frame(sequence.composition, sequence.videoComposition, at: seconds)
    }

    private func frame(_ asset: AVAsset, _ videoComposition: AVVideoComposition? = nil, at seconds: Double) async throws -> Frame {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = videoComposition
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for await result in generator.images(for: [t(seconds)]) {
            let image = try result.image
            var data = [UInt8](repeating: 0, count: Frame.width * Frame.height * 4)
            data.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: Frame.width, height: Frame.height, bitsPerComponent: 8,
                                        bytesPerRow: Frame.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(image, in: CGRect(x: 0, y: 0, width: Frame.width, height: Frame.height))
            }
            return Frame(data: data)
        }
        throw CancellationError()
    }

    // MARK: Model

    @Test func logoIsAddedTopRightForFiveSeconds() async throws {
        let project = await project(Fixtures.sample)
        let key = project.sequenceKey
        await project.addOverlay(url: Fixtures.logo, at: 1)
        let overlay = try #require(project.overlays.first)
        #expect(project.selectedOverlayID == overlay.id)
        #expect(overlay.start == 1 && abs(overlay.duration - 5) < 0.001)
        #expect(overlay.layout.width == 0.15 && overlay.layout.centerX > 0.8 && overlay.layout.centerY < 0.2)
        #expect(!overlay.isAudible)
        #expect(project.hasVideoChanges && !project.hasAudioChanges)
        #expect(project.sequenceKey != key)

        project.undo()
        #expect(project.overlays.isEmpty && project.selectedOverlayID == nil)
    }

    @Test func overlayIsCutOffAtTheEndOfTheVideo() async throws {
        let project = await project(Fixtures.sampleB)  // 4 s
        await project.addOverlay(url: Fixtures.sample, at: 2)  // 10 s video
        let overlay = try #require(project.overlays.first)
        #expect(abs(overlay.duration - 2) < 0.001)
        #expect(overlay.layout.border && overlay.layout.centerX > 0.5 && overlay.layout.centerY > 0.5, "PiP bottom right")
    }

    @Test func updatesAreClamped() async throws {
        let project = await project(Fixtures.sample)
        await project.addOverlay(url: Fixtures.sampleB, at: 0)
        let id = try #require(project.overlays.first?.id)
        project.updateOverlay(id, undoName: nil) {
            $0.layout.width = 3
            $0.layout.opacity = -1
            $0.layout.centerX = 2
            $0.clip.sourceRange.duration = Timecode.time(seconds: 60)
        }
        let overlay = try #require(project.overlays.first)
        #expect(overlay.layout.width == 1 && overlay.layout.opacity == 0 && overlay.layout.centerX == 1)
        #expect(abs(overlay.duration - 4) < 0.001, "no longer than its source")
        project.updateOverlay(id, undoName: nil) { $0.start = 50 }
        #expect(project.overlays[0].start <= 10 - Overlay.minDuration + 1e-9)
        #expect(project.overlays[0].end <= 10.0001)
    }

    @Test func layoutChangesOnlyTheVideoKey() async throws {
        let project = await project(Fixtures.sample)
        await project.addOverlay(url: Fixtures.logo, at: 0)
        let id = try #require(project.overlays.first?.id)
        let (sequenceKey, videoKey, audioKey) = (project.sequenceKey, project.videoKey, project.audioKey)
        project.updateOverlay(id, undoName: "Size") { $0.layout.width = 0.5 }
        #expect(project.sequenceKey == sequenceKey && project.videoKey != videoKey && project.audioKey == audioKey)
        project.updateOverlay(id, undoName: "Move") { $0.start = 2 }
        #expect(project.sequenceKey != sequenceKey)
    }

    @Test func overlaysFollowTimelineEdits() async throws {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        await project.addOverlay(url: Fixtures.logo, at: 11)
        project.rippleDelete(CMTimeRange(start: t(2), end: t(5)))
        #expect(abs(project.overlays[0].start - 8) < 0.02)
        project.move(project.clips.last!.id, to: 0)  // sample-b first: the logo moves with it
        #expect(abs(project.overlays[0].start - 1) < 0.02)
    }

    @Test func restackChangesDrawingOrder() async throws {
        let project = await project(Fixtures.sample)
        await project.addOverlay(url: Fixtures.logo, at: 0)
        await project.addOverlay(url: Fixtures.photo, at: 0)
        let logo = project.overlays[0].id
        project.restack(logo, by: 1)
        #expect(project.overlays.last?.id == logo)
        project.undo()
        #expect(project.overlays.first?.id == logo)
    }

    // MARK: Rendering

    @Test func logoKeepsItsTransparency() async throws {
        let project = await project(Fixtures.sample)
        let plain = try await frame(project, at: 1)
        await project.addOverlay(url: Fixtures.logo, at: 0)
        let id = try #require(project.overlays.first?.id)
        project.updateOverlay(id, undoName: nil) {
            $0.layout = OverlayLayout(centerX: 0.5, centerY: 0.5, width: 0.5)
        }
        // Logo: 640×320 centred (x 0.25…0.75, y ≈ 0.28…0.72); its yellow box is the middle half.
        let rendered = try await frame(project, at: 1)
        let center = rendered.rgb(0.5, 0.5)
        #expect(center.r > 220 && center.g > 220 && center.b < 40, "yellow box: \(center)")
        #expect(rendered.difference(plain, x: 0.27...0.36, y: 0.3...0.36) < 3, "transparent part shows the video")
        #expect(rendered.difference(plain, x: 0...0.2) < 2, "outside unchanged")
    }

    @Test func opacityBlends() async throws {
        let project = await project(Fixtures.sampleB)
        let plain = try await frame(project, at: 1).rgb(0.5, 0.5)
        await project.addOverlay(url: Fixtures.logo, at: 0)
        let id = try #require(project.overlays.first?.id)
        project.updateOverlay(id, undoName: nil) {
            $0.layout = OverlayLayout(centerX: 0.5, centerY: 0.5, width: 0.5, opacity: 0.5)
        }
        let mixed = try await frame(project, at: 1).rgb(0.5, 0.5)
        // Between the picture underneath and yellow (255, 255, 0), in each channel.
        for (under, over, result) in [(plain.r, 255, mixed.r), (plain.g, 255, mixed.g), (plain.b, 0, mixed.b)] {
            #expect(result >= min(under, over) - 3 && result <= max(under, over) + 3, "\(plain) → \(mixed)")
        }
        #expect(abs(mixed.b - plain.b) > 10 || abs(mixed.r - plain.r) > 10, "visibly mixed: \(plain) → \(mixed)")
    }

    @Test func pictureInPictureShowsTheOtherVideo() async throws {
        let project = await project(Fixtures.sample)
        let plain = try await frame(project, at: 2)
        await project.addOverlay(url: Fixtures.sampleB, at: 1)
        let id = try #require(project.overlays.first?.id)
        project.updateOverlay(id, undoName: nil) {
            $0.layout = OverlayLayout(centerX: 0.5, centerY: 0.5, width: 0.5, border: true)
        }
        let rendered = try await frame(project, at: 2)
        // Inside: sample-b 1 s in (the overlay started at 1 s), scaled into the middle half.
        let inner = try await frame(AVURLAsset(url: Fixtures.sampleB), at: 1)
        var expectedDifference = 0.0, count = 0.0
        for y in stride(from: 0.3, to: 0.7, by: 0.05) {
            for x in stride(from: 0.3, to: 0.7, by: 0.05) {
                let a = rendered.rgb(x, y), b = inner.rgb((x - 0.25) * 2, (y - 0.25) * 2)
                expectedDifference += Double(abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b)) / 3
                count += 1
            }
        }
        #expect(expectedDifference / count < 12, "\(expectedDifference / count)")
        #expect(rendered.difference(plain, x: 0...0.2) < 2)

        // Before the overlay starts the frame is unchanged.
        let before = try await frame(project, at: 0.5)
        #expect(before.difference(try await frame(AVURLAsset(url: Fixtures.sample), at: 0.5)) < 3)
    }

    @Test func overlayFades() async throws {
        let project = await project(Fixtures.sampleB)
        let plain = try await frame(project, at: 1)
        await project.addOverlay(url: Fixtures.logo, at: 1)
        let id = try #require(project.overlays.first?.id)
        project.updateOverlay(id, undoName: nil) {
            $0.layout = OverlayLayout(centerX: 0.5, centerY: 0.5, width: 0.5, fadeIn: 1)
        }
        #expect(try await frame(project, at: 1).difference(plain) < 2, "invisible at the start of its fade")
        #expect(try await frame(project, at: 2.5).difference(plain) > 5)
    }

    // MARK: Sound and export

    @Test func overlaySoundIsOffUntilTurnedOn() async throws {
        let project = await project(Fixtures.sample)
        await project.addOverlay(url: Fixtures.sampleB, at: 2)
        let id = try #require(project.overlays.first?.id)
        var snapshot = project.snapshot
        var sequence = try await SequenceBuilder.build(snapshot)
        let placement = try #require(sequence.overlayPlacements.first)
        let track = try #require(placement.audioTrackID)
        #expect(volume(AudioMixBuilder.build(for: sequence, project: snapshot, analyses: project.analyses), track: track, at: 3) == 0)

        let (sequenceKey, audioKey) = (project.sequenceKey, project.audioKey)
        project.updateOverlay(id, undoName: "Unmute") { $0.clip.audio.isMuted = false }
        #expect(project.sequenceKey == sequenceKey && project.audioKey != audioKey)
        #expect(project.hasAudioChanges)
        snapshot = project.snapshot
        sequence = try await SequenceBuilder.build(snapshot)
        #expect(volume(AudioMixBuilder.build(for: sequence, project: snapshot, analyses: project.analyses), track: track, at: 3) == 1)
    }

    private func volume(_ mix: AVAudioMix?, track: CMPersistentTrackID, at seconds: Double) -> Double? {
        guard let input = mix?.inputParameters.first(where: { $0.trackID == track }) else { return nil }
        var start: Float = 0, end: Float = 0
        var range = CMTimeRange.zero
        guard input.getVolumeRamp(for: t(seconds), startVolume: &start, endVolume: &end, timeRange: &range) else { return nil }
        let fraction = (seconds - range.start.seconds) / max(range.duration.seconds, 1e-9)
        return Double(start) + (Double(end) - Double(start)) * fraction
    }

    @Test func exportsWithOverlays() async throws {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        await project.addOverlay(url: Fixtures.logo, at: 0)
        await project.addOverlay(url: Fixtures.sampleSmall, at: 3)
        let output = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: output) }
        await #expect(throws: ExportError.self) {
            try await Exporter.export(project.snapshot, preset: .passthrough, to: output)
        }
        try await Exporter.export(project.snapshot, preset: .h264, to: output)
        let result = try await Clip.load(from: output)
        #expect(abs(result.duration.seconds - 14) < 0.1)
        let exported = try await frame(result.asset, at: 1)
        let rendered = try await frame(project, at: 1)
        #expect(exported.difference(rendered) < 4)
    }
}
