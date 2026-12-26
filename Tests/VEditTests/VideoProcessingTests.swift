import AVFoundation
import Testing
@testable import VEdit

/// Picture settings, transitions, speed and titles in the project, the composition and the export.
@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct VideoProcessingTests {
    private func t(_ seconds: Double) -> CMTime { Timecode.time(seconds: seconds) }

    private func project(_ urls: URL...) async -> EditorProject {
        let project = EditorProject()
        await project.open(urls: urls)
        return project
    }

    // MARK: Frames

    private func frame(_ sequence: JoinedSequence, at seconds: Double) async throws -> [UInt8] {
        try await frame(of: sequence.composition, videoComposition: sequence.videoComposition, at: t(seconds))
    }

    private func frame(of asset: AVAsset, videoComposition: AVVideoComposition? = nil, at time: CMTime) async throws -> [UInt8] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.videoComposition = videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for await result in generator.images(for: [time]) {
            return pixels(try result.image)
        }
        throw CancellationError()
    }

    private let gridWidth = 64, gridHeight = 36

    /// RGBA pixels scaled to 64×36 (row 0 is the top).
    private func pixels(_ image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: gridWidth * gridHeight * 4)
        data.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: gridWidth, height: gridHeight, bitsPerComponent: 8,
                                    bytesPerRow: gridWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: gridWidth, height: gridHeight))
        }
        return data
    }

    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
    }

    /// Mean RGB value (0...255) of the columns `columns` and rows `rows` of a 64×36 frame.
    private func brightness(_ frame: [UInt8], columns: Range<Int>? = nil, rows: Range<Int>? = nil) -> Double {
        var sum = 0, count = 0
        for y in rows ?? 0..<gridHeight {
            for x in columns ?? 0..<gridWidth {
                let i = (y * gridWidth + x) * 4
                sum += Int(frame[i]) + Int(frame[i + 1]) + Int(frame[i + 2])
                count += 3
            }
        }
        return Double(sum) / Double(count)
    }

    // MARK: Orientation

    @Test func portraitClipIsShownUpright() async throws {
        let project = await project(Fixtures.samplePortrait)
        let clip = project.clips[0]
        #expect(clip.naturalSize == CGSize(width: 720, height: 1280), "displayed size")
        let sequence = try await SequenceBuilder.build(project.snapshot)
        #expect(sequence.renderSize == CGSize(width: 720, height: 1280))
        // AVFoundation's own rendering of the rotated track is the reference.
        let rendered = try await frame(sequence, at: 1)
        let reference = try await frame(of: clip.asset, at: t(1))
        #expect(difference(rendered, reference) < 4, "\(difference(rendered, reference))")
    }

    @Test func portraitClipIsPillarboxedInLandscapeOutput() async throws {
        let project = await project(Fixtures.sampleB, Fixtures.samplePortrait)
        let sequence = try await SequenceBuilder.build(project.snapshot)
        #expect(sequence.renderSize == CGSize(width: 1280, height: 720))
        let rendered = try await frame(sequence, at: 5)
        // 720×1280 fitted into 720 high is 405 wide: bars of 437 px (≈ 21 of 64 columns) each side.
        #expect(brightness(rendered, columns: 0..<18) < 2)
        #expect(brightness(rendered, columns: 46..<64) < 2)
        #expect(brightness(rendered, columns: 24..<40) > 30)
    }

    // MARK: Picture settings

    @Test func pictureSettingsChangeTheVideoKeyOnly() async throws {
        let project = await project(Fixtures.sample)
        let id = project.clips[0].id
        let sequenceKey = project.sequenceKey, videoKey = project.videoKey
        #expect(!project.hasVideoChanges)

        project.updateVideo(of: id, undoName: "Exposure") { $0.color.exposure = 1 }
        #expect(project.videoKey != videoKey)
        #expect(project.sequenceKey == sequenceKey, "no rebuild of the composition")
        #expect(project.hasVideoChanges)
        #expect(!project.hasAudioChanges)

        project.undo()
        #expect(project.clips[0].video.isNeutral)
        #expect(!project.hasVideoChanges)
    }

    @Test func compositorAppliesPictureSettings() async throws {
        let project = await project(Fixtures.sample)
        let id = project.clips[0].id
        let plain = try await frame(try await SequenceBuilder.build(project.snapshot), at: 2)

        project.updateVideo(of: id, undoName: nil) { $0.color.exposure = 1 }
        let brighter = try await frame(try await SequenceBuilder.build(project.snapshot), at: 2)
        #expect(brightness(brighter) > brightness(plain) + 5, "much of testsrc2 is saturated, so the gain is modest")

        project.updateVideo(of: id, undoName: nil) {
            $0.color.exposure = 0
            $0.flipHorizontal = true
        }
        let mirrored = try await frame(try await SequenceBuilder.build(project.snapshot), at: 2)
        var expected = plain
        for y in 0..<gridHeight {
            for x in 0..<gridWidth {
                for c in 0..<4 { expected[(y * gridWidth + x) * 4 + c] = plain[(y * gridWidth + gridWidth - 1 - x) * 4 + c] }
            }
        }
        #expect(difference(mirrored, expected) < difference(mirrored, plain) / 3)
    }

    @Test func videoFadeStartsFromBlack() async throws {
        let project = await project(Fixtures.sample)
        let plain = try await frame(try await SequenceBuilder.build(project.snapshot), at: 1)
        project.updateVideo(of: project.clips[0].id, undoName: nil) { $0.fadeIn = 2 }
        let sequence = try await SequenceBuilder.build(project.snapshot)
        #expect(brightness(try await frame(sequence, at: 0)) < 2)
        let half = brightness(try await frame(sequence, at: 1))
        #expect(half > brightness(plain) * 0.3 && half < brightness(plain) * 0.85, "\(half) of \(brightness(plain))")
        #expect(abs(brightness(try await frame(sequence, at: 3)) - brightness(try await frame(of: project.clips[0].asset, at: t(3)))) < 3)
    }

    // MARK: Speed

    @Test func doubleSpeedHalvesTheClip() async throws {
        let project = await project(Fixtures.sample)
        let clip = project.clips[0]
        let key = project.sequenceKey
        project.updateClip(clip.id, undoName: "Speed") { $0.speed = 2 }
        #expect(project.sequenceKey != key)
        #expect(abs(project.totalDuration.seconds - 5) < 0.05)
        #expect(project.hasVideoChanges && project.hasAudioChanges)

        let sequence = try await SequenceBuilder.build(project.snapshot)
        #expect(abs(sequence.duration.seconds - 5) < 0.05)
        let rendered = try await frame(sequence, at: 1.5)
        let expected = try await frame(of: clip.asset, at: t(3))
        let wrong = try await frame(of: clip.asset, at: t(1.5))
        #expect(difference(rendered, expected) < difference(rendered, wrong) / 4)
    }

    @Test func speedIsClampedAndTrimsStayInSourceTime() async throws {
        let project = await project(Fixtures.sample)
        let id = project.clips[0].id
        project.updateClip(id, undoName: nil) { $0.speed = 50 }
        #expect(project.clips[0].speed == Speed.range.upperBound)
        project.updateClip(id, undoName: nil) { $0.speed = 0.5 }
        project.trim(id, to: CMTimeRange(start: t(2), end: t(6)))
        #expect(abs(project.totalDuration.seconds - 8) < 0.05, "4 s of source at half speed")
        #expect(project.segments[0].sourceTime(at: t(3)).seconds.isApproximately(3.5))
    }

    // MARK: Transitions

    @Test func transitionOverlapsNeighboursAndIsCapped() async throws {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        let first = project.clips[0].id
        let key = project.sequenceKey
        project.updateClip(first, undoName: "Transition") { $0.transition = Transition(kind: .crossDissolve, duration: 1) }
        #expect(project.sequenceKey != key)
        #expect(abs(project.totalDuration.seconds - 13) < 0.05)
        #expect(project.segments[1].start.seconds.isApproximately(9))

        project.updateClip(first, undoName: nil) { $0.transition?.duration = 3 }
        #expect(TimelineLayout.transitionDuration(after: 0, in: project.clips) == 2, "half of the shorter clip")
        #expect(abs(project.totalDuration.seconds - 12) < 0.05)

        // The last clip has no next clip: its transition does nothing.
        project.updateClip(project.clips[1].id, undoName: nil) { $0.transition = Transition() }
        #expect(abs(project.totalDuration.seconds - 12) < 0.05)
    }

    @Test func crossDissolveMixesBothClips() async throws {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        let (a, b) = (project.clips[0], project.clips[1])
        project.updateClip(a.id, undoName: nil) { $0.transition = Transition(kind: .crossDissolve, duration: 2) }
        let sequence = try await SequenceBuilder.build(project.snapshot)
        #expect(abs(sequence.duration.seconds - 12) < 0.05)

        // Overlap 8…10 s; at 9 s both pictures count half.
        let mid = try await frame(sequence, at: 9)
        let outgoing = try await frame(of: a.asset, at: t(9))
        let incoming = try await frame(of: b.asset, at: t(1))
        // Core Image blends in linear light, so the expected mix is the average of linear values.
        func linear(_ v: UInt8) -> Double {
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        func encoded(_ l: Double) -> UInt8 {
            let c = l <= 0.0031308 ? l * 12.92 : 1.055 * pow(l, 1 / 2.4) - 0.055
            return UInt8((min(max(c, 0), 1) * 255).rounded())
        }
        let average = zip(outgoing, incoming).map { encoded((linear($0) + linear($1)) / 2) }
        #expect(difference(mid, average) < 9, "\(difference(mid, average))")
        #expect(difference(mid, average) < difference(mid, outgoing) / 2)
        #expect(difference(mid, average) < difference(mid, incoming) / 2)

        // After the transition only the second clip is seen.
        let after = try await frame(sequence, at: 11)
        #expect(difference(after, try await frame(of: b.asset, at: t(3))) < 4)
    }

    @Test func dipToBlackIsBlackInTheMiddle() async throws {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        project.updateClip(project.clips[0].id, undoName: nil) { $0.transition = Transition(kind: .dipToBlack, duration: 2) }
        let sequence = try await SequenceBuilder.build(project.snapshot)
        #expect(brightness(try await frame(sequence, at: 9)) < 3)
        #expect(brightness(try await frame(sequence, at: 8.5)) > 10)
    }

    @Test func transitionCrossfadesTheAudio() async throws {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        project.updateClip(project.clips[0].id, undoName: nil) { $0.transition = Transition(kind: .crossDissolve, duration: 2) }
        let snapshot = project.snapshot
        let sequence = try await SequenceBuilder.build(snapshot)
        let mix = try #require(AudioMixBuilder.build(for: sequence, project: snapshot, analyses: project.analyses))
        let first = try #require(sequence.placements[0].audioTrackID)
        let second = try #require(sequence.placements[1].audioTrackID)
        #expect(volume(mix, track: first, at: 7.9).isApproximately(1, tolerance: 0.01))
        #expect(volume(mix, track: first, at: 9).isApproximately(0.5, tolerance: 0.05))
        #expect(volume(mix, track: second, at: 9).isApproximately(0.5, tolerance: 0.05))
        #expect(volume(mix, track: second, at: 10.5).isApproximately(1, tolerance: 0.01))
    }

    /// Volume of `track` at `seconds`, interpolated within the ramp that covers it.
    private func volume(_ mix: AVAudioMix, track: CMPersistentTrackID, at seconds: Double) -> Double {
        guard let input = mix.inputParameters.first(where: { $0.trackID == track }) else { return 1 }
        var cursor = CMTime.zero
        var last = 1.0
        for _ in 0..<10_000 {
            var start: Float = 0, end: Float = 0
            var range = CMTimeRange.zero
            guard input.getVolumeRamp(for: cursor, startVolume: &start, endVolume: &end, timeRange: &range) else { return last }
            if range.containsTime(t(seconds)) {
                let fraction = (seconds - range.start.seconds) / max(range.duration.seconds, 1e-9)
                return Double(start) + (Double(end) - Double(start)) * fraction
            }
            if range.start.seconds > seconds { return last }
            last = Double(end)
            // Step just past this ramp (a lookup exactly at its end may return it again).
            cursor = max(range.end, cursor) + CMTime(value: 1, timescale: 600)
        }
        return last
    }

    // MARK: Titles

    @Test func titlesCanBeAddedChangedAndRemoved() async throws {
        let project = await project(Fixtures.sampleB)  // 4 s
        let key = project.videoKey
        let id = try #require(project.addTitle(at: 3, text: "Hello"))
        #expect(project.selectedTitleID == id)
        #expect(project.videoKey != key)
        #expect(project.hasVideoChanges)
        let title = try #require(project.selectedTitle)
        #expect(title.end <= 4.0001, "fits inside the video")

        project.updateTitle(id, undoName: "Move") { $0.start = 10 }
        #expect(project.selectedTitle.map { $0.end.isApproximately(4) } == true, "kept inside the video")
        project.updateTitle(id, undoName: "Length") { $0.duration = 0 }
        #expect(project.selectedTitle?.duration == TitleOverlay.minDuration)
        project.updateTitle(id, undoName: "Size") { $0.size = 5 }
        #expect(project.selectedTitle?.size == TitleOverlay.sizeRange.upperBound)

        project.removeTitle(id)
        #expect(project.titles.isEmpty && project.selectedTitleID == nil)
        project.undo()
        #expect(project.titles.count == 1)
        project.undo(); project.undo()  // size, length (the clamped move changed nothing, so no undo step)
        #expect(project.titles.first?.text == "Hello" && project.titles.first?.start.isApproximately(title.start) == true)
        project.undo()
        #expect(project.titles.isEmpty)
    }

    @Test func titleAppearsInTheRenderedFrame() async throws {
        let project = await project(Fixtures.sample)
        let plain = try await frame(try await SequenceBuilder.build(project.snapshot), at: 2)
        let id = try #require(project.addTitle(at: 1, text: "VEDIT TITLE"))
        project.updateTitle(id, undoName: nil) {
            $0.position = .top
            $0.size = 0.15
        }
        let sequence = try await SequenceBuilder.build(project.snapshot)
        let titled = try await frame(sequence, at: 2)
        let top = difference(Array(titled[0..<(10 * gridWidth * 4)]), Array(plain[0..<(10 * gridWidth * 4)]))
        let bottom = difference(Array(titled[(26 * gridWidth * 4)...]), Array(plain[(26 * gridWidth * 4)...]))
        #expect(top > 5, "title drawn at the top (\(top))")
        #expect(bottom < 2, "rest unchanged (\(bottom))")
        #expect(difference(try await frame(sequence, at: 0.5), try await frame(of: project.clips[0].asset, at: t(0.5))) < 4,
                "not before it starts")
    }

    @Test func openingANewProjectRemovesTitles() async {
        let project = await project(Fixtures.sample)
        _ = project.addTitle(at: 1)
        await project.open(urls: [Fixtures.sampleB])
        #expect(project.titles.isEmpty)
    }

    // MARK: Export

    @Test func passthroughIsRefusedWhenThePictureChanged() async throws {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        project.updateVideo(of: project.clips[0].id, undoName: nil) { $0.look = .sepia }
        let output = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: output) }
        await #expect(throws: ExportError.self) {
            try await Exporter.export(project.snapshot, preset: .passthrough, to: output)
        }
    }

    @Test func exportWithSpeedTransitionAndTitle() async throws {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        project.updateClip(project.clips[0].id, undoName: nil) {
            $0.speed = 2
            $0.transition = Transition(kind: .crossDissolve, duration: 1)
        }
        _ = project.addTitle(at: 0.5, text: "Export")
        #expect(abs(project.totalDuration.seconds - 8) < 0.05, "5 s + 4 s − 1 s")

        let output = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: output) }
        try await Exporter.export(project.snapshot, preset: .h264, to: output)
        let result = try await Clip.load(from: output)
        #expect(abs(result.duration.seconds - 8) < 0.1)
        #expect(result.naturalSize == CGSize(width: 1280, height: 720))
        let audio = try #require(try await result.asset.loadTracks(withMediaType: .audio).first)
        #expect(abs(try await audio.load(.timeRange).duration.seconds - 8) < 0.15)

        // 7 s in is 3 s into the second clip.
        let exported = try await frame(of: result.asset, at: t(7))
        #expect(difference(exported, try await frame(of: project.clips[1].asset, at: t(3))) < 6)
    }
}

private extension Double {
    func isApproximately(_ other: Double, tolerance: Double = 0.01) -> Bool { abs(self - other) <= tolerance }
}
