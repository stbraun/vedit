import AVFoundation
import Testing
@testable import VEdit

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct MediaBinTests {
    @Test func loadedAndImportedMediaIsListed() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        #expect(project.mediaBin == [Fixtures.sample])
        #expect(project.isInUse(Fixtures.sample))

        project.addToBin([Fixtures.sampleB, Fixtures.music, Fixtures.sample])
        #expect(project.mediaBin == [Fixtures.sample, Fixtures.sampleB, Fixtures.music])
        #expect(!project.isInUse(Fixtures.sampleB))
        #expect(project.undoActionName == "Import Media")

        // A text file isn't media.
        let text = Fixtures.temporaryURL("txt")
        project.addToBin([text])
        #expect(project.mediaBin.count == 3)
        #expect(project.errorMessage != nil)
        project.errorMessage = nil

        project.undo()
        #expect(project.mediaBin == [Fixtures.sample])
    }

    @Test func removedClipsStayInTheBin() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB])
        project.remove(project.clips[1].id)
        #expect(project.clips.count == 1)
        #expect(project.mediaBin == [Fixtures.sample, Fixtures.sampleB])

        // Used media can't be removed from the bin; unused can.
        project.removeFromBin(Fixtures.sample)
        #expect(project.mediaBin.count == 2)
        project.removeFromBin(Fixtures.sampleB)
        #expect(project.mediaBin == [Fixtures.sample])
    }

    @Test func insertsAtTheNearestBoundary() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sample])
        let first = project.clips[0].id, second = project.clips[1].id
        #expect(project.insertionIndex(near: Timecode.time(seconds: 2)) == 0)
        #expect(project.insertionIndex(near: Timecode.time(seconds: 8)) == 1)
        #expect(project.insertionIndex(near: Timecode.time(seconds: 30)) == 2)

        await project.insert(urls: [Fixtures.sampleB], near: Timecode.time(seconds: 9))
        #expect(project.clips.count == 3)
        #expect(project.clips[0].id == first && project.clips[2].id == second)
        #expect(project.clips[1].url == Fixtures.sampleB)
        #expect(project.selectedClipID == project.clips[1].id)
        #expect(project.undoActionName == "Insert Clip")
        project.undo()
        #expect(project.clips.map(\.id) == [first, second])
    }

    @Test func binIsSavedWithTheProject() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("bin.veditproj")

        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        project.addToBin([Fixtures.sampleB, Fixtures.photo])
        try project.save(to: url)
        // Only unused media is written separately.
        #expect(project.projectFile(relativeTo: directory).bin?.count == 2)

        let reopened = EditorProject()
        await reopened.openProject(at: url)
        #expect(reopened.errorMessage == nil)
        #expect(Set(reopened.mediaBin.map(\.standardizedFileURL))
                == Set([Fixtures.sample, Fixtures.sampleB, Fixtures.photo].map(\.standardizedFileURL)))
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct MultiSelectionTests {
    private func project(clips count: Int) async -> EditorProject {
        let project = EditorProject()
        await project.open(urls: Array(repeating: Fixtures.sampleB, count: count))
        return project
    }

    @Test func togglingAndExtending() async throws {
        let project = await project(clips: 4)
        let ids = project.clips.map(\.id)
        project.selectClip(ids[0])
        #expect(project.selectedClipIDs == [ids[0]])
        project.selectClip(ids[2], toggling: true)
        #expect(project.selectedClipIDs == [ids[0], ids[2]])
        #expect(project.selectedClipID == ids[2])
        project.selectClip(ids[2], toggling: true)
        #expect(project.selectedClipIDs == [ids[0]])
        #expect(project.selectedClipID == ids[0])
        project.selectClip(ids[3], extending: true)
        #expect(project.selectedClipIDs == Set(ids))
        project.selectClip(ids[1])
        #expect(project.selectedClipIDs == [ids[1]])
        project.selectAllClips()
        #expect(project.selectedClipIDs.count == 4)
        // Setting a clip that is already selected keeps the selection; nil clears it.
        project.selectedClipID = ids[3]
        #expect(project.selectedClipIDs.count == 4)
        project.selectedClipID = nil
        #expect(project.selectedClipIDs.isEmpty)
    }

    @Test func movesAndRemovesTogether() async throws {
        let project = await project(clips: 4)
        let ids = project.clips.map(\.id)
        project.selectClip(ids[0])
        project.selectClip(ids[2], toggling: true)

        // A scattered selection is gathered where the first selected clip lands.
        #expect(project.canMoveSelection(by: -1))
        project.moveSelection(by: 1)
        #expect(project.clips.map(\.id) == [ids[1], ids[0], ids[2], ids[3]])
        project.moveSelection(by: 1)
        #expect(project.clips.map(\.id) == [ids[1], ids[3], ids[0], ids[2]])
        #expect(!project.canMoveSelection(by: 1))
        project.move([ids[0], ids[2]], to: 0)
        #expect(project.clips.map(\.id) == [ids[0], ids[2], ids[1], ids[3]])

        project.removeSelectedClips()
        #expect(project.clips.map(\.id) == [ids[1], ids[3]])
        #expect(project.undoActionName == "Remove Clips")
        #expect(project.selectedClipIDs.count == 1)
        project.undo()
        #expect(project.clips.count == 4)
    }

    @Test func pastesSettingsToTheSelection() async throws {
        let project = await project(clips: 3)
        let ids = project.clips.map(\.id)
        project.updateClip(ids[0], undoName: "Change") {
            $0.video.fadeIn = 0.5
            $0.audio.gainDB = -6
            $0.speed = 2
            $0.transition = Transition()
        }
        project.copyClipSettings(from: ids[0])
        project.selectClip(ids[1])
        project.selectClip(ids[2], extending: true)
        #expect(project.canPasteClipSettings)

        project.pasteClipSettings(.picture)
        #expect(project.clips[1].video.fadeIn == 0.5 && project.clips[2].video.fadeIn == 0.5)
        #expect(project.clips[1].audio.gainDB == 0 && project.clips[1].speed == 1)
        #expect(project.undoActionName == "Paste Picture Settings")

        project.pasteClipSettings()
        #expect(project.clips[1].audio.gainDB == -6 && project.clips[2].speed == 2)
        // No transition after the last clip.
        #expect(project.clips[1].transition != nil && project.clips[2].transition == nil)
        project.undo()
        #expect(project.clips[1].speed == 1 && project.clips[1].video.fadeIn == 0.5)
    }

    @Test func setsTransitionsAndPanOnSelectedPhotos() async throws {
        let project = EditorProject()
        await project.open(urls: Array(repeating: Fixtures.photo, count: 4))
        let ids = project.clips.map(\.id)
        project.updateClip(ids[1], undoName: "Change") {
            $0.video.motion = Motion(.panLeft)
            $0.video.fadeIn = 0.5
            $0.transition = Transition(kind: .dipToBlack, duration: 0.4)
        }
        // The clip clicked last is the timeline's last one, which can't have a transition.
        project.selectClip(ids[1])
        project.selectClip(ids[3], extending: true)
        let selection = project.selectedClipIDs
        #expect(project.clipsWithNext(in: selection).map(\.id) == [ids[1], ids[2]])
        #expect(project.commonValue(of: selection) { $0.video.fadeIn } == nil)
        #expect(project.commonValue(of: selection) { $0.speed } == 1)

        project.setTransition(.crossDissolve, for: selection)
        #expect(project.clips.map { $0.transition?.kind } == [nil, .crossDissolve, .crossDissolve, nil])
        #expect(project.clips[1].transition?.duration == 0.4 && project.clips[2].transition?.duration == 1)
        #expect(abs(project.totalDuration.seconds - (20 - 1.4)) < 1e-6)

        // Clips that already move keep their movement, and other settings stay.
        project.setPanAndZoom(true, for: selection)
        #expect(project.clips.map(\.video.motion) == [nil, Motion(.panLeft), Motion(), Motion()])
        #expect(project.clips.map(\.video.fadeIn) == [0, 0.5, 0, 0])

        // One undo step for all clips; the selection stays.
        project.undo()
        #expect(project.clips.map(\.video.motion) == [nil, Motion(.panLeft), nil, nil])
        #expect(project.selectedClipIDs == selection)
        project.undo()
        #expect(project.clips[1].transition?.kind == .dipToBlack && project.clips[2].transition == nil)
    }

    @Test func setsTheLengthOfSelectedPhotos() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.photo, Fixtures.sampleB, Fixtures.photo, Fixtures.photo])
        let ids = project.clips.map(\.id)
        func lengths() -> [Double] { project.clips.map { ($0.timelineDuration.seconds * 1000).rounded() / 1000 } }
        #expect(lengths() == [5, 4, 5, 5])
        project.updateClip(ids[2], undoName: "Speed") { $0.speed = 2 }
        // Near the end of the photo's movie: the used part has to start earlier.
        project.trim(ids[3], to: CMTimeRange(start: CMTime(value: 598, timescale: 1), end: CMTime(value: 600, timescale: 1)))
        let title = try #require(project.addTitle(at: 7))

        project.setPhotoLength(3, for: Set(ids))
        #expect(lengths() == [3, 4, 3, 3])
        #expect(project.clips[3].sourceRange.start.seconds == 597)
        #expect(project.undoActionName == "Photo Length")
        // The title stays with the picture under it.
        #expect(abs(try #require(project.titles.first { $0.id == title }).start - 5) < 1e-3)

        project.undo()
        #expect(lengths() == [5, 4, 2.5, 2])
        project.setPhotoLength(0, for: [ids[0]])
        #expect(lengths()[0] == 0.2)
        project.setPhotoLength(5000, for: [ids[0]])
        #expect(lengths()[0] == 600)
        // A movie has no photo length: no undo step.
        let revision = project.revision
        project.setPhotoLength(2, for: [ids[1]])
        #expect(project.revision == revision)
    }

    @Test func leavesKeyframedAndUnchangedClipsAlone() async throws {
        let project = await project(clips: 2)
        let ids = project.clips.map(\.id)
        project.updateVideo(of: ids[0], undoName: "Keyframe") {
            $0.animation = PictureAnimation([PictureKeyframe(time: 0, color: ColorAdjustments(), framing: Motion.Framing())])
        }
        project.setPanAndZoom(true, for: Set(ids))
        #expect(project.clips[0].video.motion == nil && project.clips[1].video.motion != nil)

        // Nothing to change: no undo step.
        project.updateClips(Set(ids), undoName: "Nothing") { $0.speed = 1 }
        #expect(project.undoActionName == "Pan and Zoom")
    }
}

struct ShuttleTests {
    @Test func speedsUpSlowsDownAndTurns() {
        let next = PlayerController.nextShuttleRate
        #expect(next(0, true) == 1)
        #expect(next(1, true) == 2)
        #expect(next(4, true) == 8)
        #expect(next(8, true) == 8)
        #expect(next(0, false) == -1)
        #expect(next(-2, false) == -4)
        #expect(next(4, false) == 2)
        #expect(next(1, false) == 0)
        #expect(next(-1, true) == 0)
    }
}
