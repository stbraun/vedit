import AVFoundation
import Testing
@testable import VEdit

/// J- and L-cuts and detached sound.
@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct SplitEditTests {
    private func t(_ seconds: Double) -> CMTime { Timecode.time(seconds: seconds) }

    /// sample.mov trimmed to 0–8 s (2 s of media left after it), then sample-b.mov from 1.5 s.
    private func twoClips() async throws -> EditorProject {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB])
        try #require(project.clips.count == 2)
        project.trim(project.clips[0].id, to: CMTimeRange(start: .zero, end: t(8)))
        project.trim(project.clips[1].id, to: CMTimeRange(start: t(1.5), end: project.clips[1].duration))
        return project
    }

    /// The composition segment of `track` that starts at `time` on the timeline.
    private func segment(_ sequence: JoinedSequence, track id: CMPersistentTrackID?, at time: Double) throws -> AVCompositionTrackSegment {
        let track = try #require(sequence.composition.tracks.first { $0.trackID == id })
        return try #require(track.segments.first { !$0.isEmpty && abs($0.timeMapping.target.start.seconds - time) < 0.01 })
    }

    @Test func lCutCarriesTheSoundUnderTheNextClip() async throws {
        let project = try await twoClips()
        let a = project.clips[0].id
        project.updateClip(a, undoName: "Split Edit") { $0.audioCutOffset = 1 }
        #expect(project.hasAudioChanges)
        let segments = project.segments
        #expect(abs(segments[0].audioRange.end.seconds - 9) < 0.001)
        #expect(abs(segments[1].audioRange.start.seconds - 9) < 0.001)
        #expect(segments[1].start == segments[0].end, "the pictures still cut at 8 s")

        let sequence = try await SequenceBuilder.build(project.snapshot)
        let first = try segment(sequence, track: sequence.placements[0].audioTrackID, at: 0)
        #expect(abs(first.timeMapping.source.end.seconds - 9) < 0.01, "plays 1 s more of the first clip's sound")
        let second = try segment(sequence, track: sequence.placements[1].audioTrackID, at: 9)
        #expect(abs(second.timeMapping.source.start.seconds - 2.5) < 0.01, "the next clip's sound starts 1 s into it")

        // Limited by the media after the cut and by the next clip's length.
        project.updateClip(a, undoName: nil) { $0.audioCutOffset = 5 }
        #expect(abs(project.segments[0].audioEndDelta - 2.5 * 0.45) < 0.001)
        project.undo()
        project.undo()
        #expect(project.clips[0].audioCutOffset == nil && project.segments[0].audioEndDelta == 0)
    }

    @Test func jCutStartsTheNextSoundEarly() async throws {
        let project = try await twoClips()
        project.updateClip(project.clips[0].id, undoName: "Split Edit") { $0.audioCutOffset = -1 }
        let segments = project.segments
        #expect(abs(segments[0].audioRange.end.seconds - 7) < 0.001)
        #expect(abs(segments[1].audioRange.start.seconds - 7) < 0.001)

        let sequence = try await SequenceBuilder.build(project.snapshot)
        let second = try segment(sequence, track: sequence.placements[1].audioTrackID, at: 7)
        #expect(abs(second.timeMapping.source.start.seconds - 0.5) < 0.01, "1 s of sound from before the next clip's in point")
        #expect(abs(second.timeMapping.target.duration.seconds - 3.5) < 0.01)

        // A J-cut can't reach before the start of the media.
        project.trim(project.clips[1].id, to: CMTimeRange(start: t(0.4), end: project.clips[1].duration))
        #expect(abs(project.segments[0].audioEndDelta + 0.4) < 0.001)
        // No split edit across a transition.
        project.updateClip(project.clips[0].id, undoName: nil) { $0.transition = Transition(kind: .crossDissolve, duration: 1) }
        #expect(project.segments[0].audioEndDelta == 0)
    }

    @Test func detachAudioMovesTheSoundToItsOwnItem() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let id = try #require(project.clips.first?.id)
        project.trim(id, to: CMTimeRange(start: t(2), end: t(7)))
        project.updateClip(id, undoName: nil) { $0.audio.gainDB = -4 }
        #expect(project.detachProblem(id) == nil)
        await project.detachAudio(id)

        let sound = try #require(project.voiceOvers.first)
        #expect(project.voiceOvers.count == 1 && sound.isDetachedSound)
        #expect(project.clips[0].audio.isMuted)
        #expect(sound.start == 0 && sound.audio.gainDB == -4 && !sound.audio.isMuted)
        #expect(abs(sound.sourceRange.start.seconds - 2) < 0.001 && abs(sound.sourceRange.duration.seconds - 5) < 0.001)
        #expect(sound.name.hasSuffix("(sound)"))

        let sequence = try await SequenceBuilder.build(project.snapshot)
        let placement = try #require(sequence.voiceOverPlacements.first)
        #expect(abs(placement.timeRange.duration.seconds - 5) < 0.01)

        project.undo()
        #expect(project.voiceOvers.isEmpty && !project.clips[0].audio.isMuted)

        project.updateClip(id, undoName: nil) { $0.speed = 2 }
        #expect(project.detachProblem(id) != nil)
    }

    @Test func splitEditsAndDetachedSoundAreSaved() async throws {
        let project = try await twoClips()
        project.updateClip(project.clips[0].id, undoName: nil) { $0.audioCutOffset = -0.5 }
        await project.detachAudio(project.clips[1].id)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vedit-split-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("split.veditproj")
        try project.save(to: url)

        let reopened = EditorProject()
        await reopened.openProject(at: url)
        #expect(reopened.errorMessage == nil)
        #expect(reopened.clips[0].audioCutOffset == -0.5 && reopened.clips[1].audio.isMuted)
        #expect(reopened.voiceOvers.count == 1 && reopened.voiceOvers[0].isDetachedSound)
        #expect(reopened.voiceOvers[0].sourceRange == project.voiceOvers[0].sourceRange)
    }
}
