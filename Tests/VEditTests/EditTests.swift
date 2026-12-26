import AVFoundation
import Testing
@testable import VEdit

/// Split, duplicate, In/Out marks, ripple delete, and titles following timeline edits.
@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct EditTests {
    private func t(_ seconds: Double) -> CMTime { Timecode.time(seconds: seconds) }

    private func project(_ urls: URL...) async -> EditorProject {
        let project = EditorProject()
        await project.open(urls: urls)
        return project
    }

    private func ranges(_ project: EditorProject) -> [[Double]] {
        project.clips.map { [($0.sourceRange.start.seconds * 1000).rounded() / 1000,
                             ($0.sourceRange.end.seconds * 1000).rounded() / 1000] }
    }

    private func close(_ a: Double, _ b: Double, _ tolerance: Double = 0.02) -> Bool { abs(a - b) <= tolerance }

    // MARK: Split

    @Test func splitMakesTwoClipsAtTheFrame() async throws {
        let project = await project(Fixtures.sample)
        let original = project.clips[0].id
        #expect(project.split(at: t(4.01)))
        #expect(ranges(project) == [[0, 4], [4, 10]], "snapped to the 4 s frame")
        #expect(project.clips[0].id == original && project.clips[1].id != original)
        #expect(project.selectedClipID == project.clips[1].id)
        #expect(close(project.totalDuration.seconds, 10))
        #expect(!project.hasVideoChanges && !project.hasAudioChanges, "a split alone changes nothing")
        let sequence = try await SequenceBuilder.build(project.snapshot)
        #expect(sequence.isPassthroughCompatible)

        project.undo()
        #expect(project.clips.count == 1 && project.clips[0].id == original)
        #expect(project.clips[0].sourceRange == project.clips[0].fullRange)
    }

    @Test func splitNearAnEdgeIsRefused() async {
        let project = await project(Fixtures.sample)
        #expect(!project.split(at: t(0.01)))
        #expect(!project.split(at: t(9.99)))
        #expect(project.clips.count == 1)
        #expect(!project.canUndo || project.undoActionName == "Open")
    }

    @Test func splitSharesOutFadesAndTransition() async {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        let id = project.clips[0].id
        project.updateClip(id, undoName: nil) {
            $0.video.fadeIn = 1
            $0.video.fadeOut = 1
            $0.audio.fadeIn = 0.5
            $0.audio.fadeOut = 0.5
            $0.transition = Transition(kind: .dipToBlack, duration: 1)
        }
        project.split(at: t(5))
        let (left, right) = (project.clips[0], project.clips[1])
        #expect(left.video.fadeIn == 1 && left.video.fadeOut == 0 && left.audio.fadeIn == 0.5 && left.audio.fadeOut == 0)
        #expect(right.video.fadeIn == 0 && right.video.fadeOut == 1 && right.audio.fadeIn == 0 && right.audio.fadeOut == 0.5)
        #expect(left.transition == nil && right.transition?.kind == .dipToBlack)
    }

    @Test func splitUsesSourceTimeOfSpedUpClips() async {
        let project = await project(Fixtures.sample)
        project.updateClip(project.clips[0].id, undoName: nil) { $0.speed = 2 }
        project.split(at: t(2))
        #expect(ranges(project) == [[0, 4], [4, 10]])
        #expect(project.clips.allSatisfy { $0.speed == 2 })
        #expect(close(project.totalDuration.seconds, 5))
    }

    @Test func splitAStill() async {
        let project = await project(Fixtures.photo)
        project.split(at: t(2))
        #expect(ranges(project) == [[0, 2], [2, 5]])
        #expect(project.clips.allSatisfy { $0.isStill })
    }

    // MARK: Duplicate

    @Test func duplicateCopiesSettings() async {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        let id = project.clips[0].id
        project.updateVideo(of: id, undoName: nil) { $0.look = .noir }
        project.duplicate(id)
        #expect(project.clips.count == 3)
        #expect(project.clips[1].id != id && project.clips[1].url == Fixtures.sample)
        #expect(project.clips[1].video.look == .noir)
        #expect(project.selectedClipID == project.clips[1].id)
        #expect(close(project.totalDuration.seconds, 24))
        project.undo()
        #expect(project.clips.count == 2)
    }

    // MARK: Marks and ripple delete

    @Test func marksFormARange() async {
        let project = await project(Fixtures.sample)
        #expect(project.markedRange == nil)
        project.setMarkIn(t(3))
        #expect(project.markedRange == CMTimeRange(start: t(3), end: t(10)), "In only: to the end")
        project.setMarkOut(t(6))
        #expect(project.markedRange == CMTimeRange(start: t(3), end: t(6)))
        project.setMarkIn(t(7))
        #expect(project.markOut == nil, "In after Out drops Out")
        project.setMarkOut(t(2))
        #expect(project.markIn == nil && project.markedRange == CMTimeRange(start: .zero, end: t(2)))
        project.clearMarks()
        #expect(project.markedRange == nil)
    }

    @Test func rippleDeleteInsideOneClip() async throws {
        let project = await project(Fixtures.sample)
        project.setMarkIn(t(2))
        project.setMarkOut(t(5))
        project.rippleDelete()
        #expect(ranges(project) == [[0, 2], [5, 10]])
        #expect(close(project.totalDuration.seconds, 7))
        #expect(project.markedRange == nil, "marks are cleared")
        #expect(project.pendingPlayhead == t(2))

        // The frame after the cut is the source frame after the deleted part.
        let sequence = try await SequenceBuilder.build(project.snapshot)
        let generator = AVAssetImageGenerator(asset: sequence.composition)
        generator.videoComposition = sequence.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let source = AVAssetImageGenerator(asset: project.clips[0].asset)
        source.requestedTimeToleranceBefore = .zero
        source.requestedTimeToleranceAfter = .zero
        let cut = try await mean(generator, at: t(2.5))
        let expected = try await mean(source, at: t(5.5))
        let wrong = try await mean(source, at: t(2.5))
        #expect(abs(cut - expected) < abs(cut - wrong) / 4 + 0.5, "\(cut) \(expected) \(wrong)")

        project.undo()
        #expect(project.clips.count == 1 && close(project.totalDuration.seconds, 10))
    }

    @Test func rippleDeleteAcrossClips() async {
        let project = await project(Fixtures.sample, Fixtures.sampleB, Fixtures.sampleSmall)  // 10 + 4 + 5
        project.rippleDelete(CMTimeRange(start: t(8), end: t(15)))
        #expect(ranges(project) == [[0, 8], [1, 5]], "sample-b removed, sample-small trimmed by 1 s")
        #expect(project.clips.map(\.url) == [Fixtures.sample, Fixtures.sampleSmall])
        #expect(close(project.totalDuration.seconds, 12))
    }

    @Test func rippleDeleteOfEverythingButOneClip() async {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        let b = project.clips[1].id
        project.selectedClipID = b
        project.rippleDelete(CMTimeRange(start: t(10), end: t(14)))
        #expect(project.clips.count == 1)
        #expect(project.selectedClipID == project.clips[0].id)
    }

    // MARK: Titles follow edits

    @Test func titlesRippleWithDeletes() async throws {
        let project = await project(Fixtures.sample)
        let before = try #require(project.addTitle(at: 1))
        project.updateTitle(before, undoName: nil) { $0.duration = 2 }        // 1…3, crosses the cut
        let inside = try #require(project.addTitle(at: 3.2))
        project.updateTitle(inside, undoName: nil) { $0.duration = 1 }        // 3.2…4.2, inside
        let after = try #require(project.addTitle(at: 6))                     // 6…9, after

        project.rippleDelete(CMTimeRange(start: t(2), end: t(5)))
        #expect(project.titles.count == 2)
        #expect(!project.titles.contains { $0.id == inside })
        let crossing = try #require(project.titles.first { $0.id == before })
        #expect(close(crossing.start, 1) && close(crossing.duration, 1), "cut back to end at the cut")
        let moved = try #require(project.titles.first { $0.id == after })
        #expect(close(moved.start, 3) && close(moved.duration, 3))

        project.undo()
        #expect(project.titles.count == 3)
        #expect(project.titles.first { $0.id == after }.map { close($0.start, 6) } == true)
    }

    @Test func titlesFollowTheirClip() async throws {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        let id = try #require(project.addTitle(at: 11))                       // 1 s into sample-b
        project.updateTitle(id, undoName: nil) { $0.duration = 2 }

        project.move(project.clips[1].id, to: 0)
        #expect(project.titles[0].start.isClose(to: 1), "moved to the front with sample-b")

        project.trim(project.clips[0].id, to: CMTimeRange(start: t(0.5), end: t(4)))
        #expect(project.titles[0].start.isClose(to: 0.5), "half a second cut before it")

        project.updateClip(project.clips[0].id, undoName: nil) { $0.speed = 0.5 }
        #expect(project.titles[0].start.isClose(to: 1), "twice as far in at half speed")

        project.split(at: t(0.6))
        #expect(project.titles[0].start.isClose(to: 1), "a split moves nothing")

        project.remove(project.clips[0].id)
        #expect(project.titles[0].start.isClose(to: 0.4), "the piece before it was removed")
        #expect(project.titles[0].duration.isClose(to: 2))
    }

    @Test func titleOfARemovedClipStaysInRange() async throws {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        let id = try #require(project.addTitle(at: 11))
        project.remove(project.clips[1].id)
        let title = try #require(project.titles.first { $0.id == id })
        #expect(title.end <= 10.0001)
    }

    // MARK: Helpers

    private func mean(_ generator: AVAssetImageGenerator, at time: CMTime) async throws -> Double {
        for await result in generator.images(for: [time]) {
            let image = try result.image
            var data = [UInt8](repeating: 0, count: 16 * 9 * 4)
            data.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: 16, height: 9, bitsPerComponent: 8,
                                        bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 9))
            }
            // A signature that differs between testsrc2 frames: weighted by position.
            return data.enumerated().reduce(0.0) { $0 + Double($1.element) * Double($1.offset % 97) } / Double(data.count)
        }
        throw CancellationError()
    }
}

private extension Double {
    func isClose(to other: Double) -> Bool { abs(self - other) <= 0.02 }
}
