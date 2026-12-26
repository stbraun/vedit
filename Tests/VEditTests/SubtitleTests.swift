import AVFoundation
import Testing
@testable import VEdit

struct SRTTests {
    @Test func parsesBlocksTagsAndLineEndings() throws {
        let text = "\u{FEFF}1\r\n00:00:01,000 --> 00:00:03,500\r\n<i>Hello</i>\r\nthere\r\n\r\n"
            + "2\r\n00:00:04.250 --> 00:00:05,000 X1:0\r\n{\\an8}Second\r\n\r\n"
            + "garbage block\r\n\r\n3\r\n00:00:06,000 --> 00:00:05,000\r\nBackwards\r\n"
        let subtitles = try SRT.parse(text)
        #expect(subtitles.count == 2)
        #expect(subtitles[0].text == "Hello\nthere")
        #expect(subtitles[0].start == 1 && abs(subtitles[0].duration - 2.5) < 1e-9)
        #expect(subtitles[1].text == "Second")
        #expect(abs(subtitles[1].start - 4.25) < 1e-9)
        #expect(throws: SRT.ParseError.self) { try SRT.parse("no subtitles here") }
    }

    @Test func roundTrips() throws {
        let subtitles = [Subtitle(text: "B", start: 3723.5, duration: 1.25), Subtitle(text: "A\nline two", start: 0.04)]
        let text = SRT.string(subtitles)
        #expect(text.hasPrefix("1\n00:00:00,040 --> 00:00:02,040\nA\nline two\n\n2\n01:02:03,500 --> 01:02:04,750\nB\n"))
        let parsed = try SRT.parse(text)
        #expect(parsed.map(\.text) == ["A\nline two", "B"])
        #expect(parsed.map(\.start) == [0.04, 3723.5])
    }

    @Test func textSamplesCoverTheMovie() {
        let samples = MovieTextTracks.subtitleSamples(
            [Subtitle(text: "two", start: 3, duration: 1), Subtitle(text: "one", start: 1, duration: 2.5)], duration: 5)
        #expect(samples == [
            .init(text: "", start: 0, end: 1), .init(text: "one", start: 1, end: 3),
            .init(text: "two", start: 3, end: 4), .init(text: "", start: 4, end: 5),
        ])
        let chapters = MovieTextTracks.chapterSamples(
            [Chapter(title: "B", time: 3), Chapter(title: "A", time: 0.5), Chapter(title: "late", time: 9)], duration: 5)
        #expect(chapters == [.init(text: "A", start: 0, end: 3), .init(text: "B", start: 3, end: 5)])
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct CaptionProjectTests {
    private func project() async -> EditorProject {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB])
        return project
    }

    @Test func subtitlesAndChaptersEditUndoAndSave() async throws {
        let project = await project()
        let first = try #require(project.addSubtitle(at: 1))
        project.addSubtitle(at: 2)
        // The first one ends where the second starts.
        #expect(project.subtitles.map(\.duration) == [1, 2])
        project.updateSubtitle(first, undoName: "Edit") { $0.text = "Hi" }
        project.addChapter(at: 0)
        project.addChapter(at: 10)
        #expect(project.chapters.map(\.title) == ["Chapter 1", "Chapter 2"])
        #expect(project.addChapter(at: 10.001) == project.chapters[1].id, "no second chapter at the same time")
        project.undo()
        #expect(project.chapters.count == 1)
        project.redo()

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("captions-\(UUID().uuidString).veditproj")
        defer { try? FileManager.default.removeItem(at: url) }
        try project.save(to: url)
        let reopened = EditorProject()
        await reopened.openProject(at: url)
        #expect(reopened.captions == project.captions)
    }

    @Test func burningInChangesThePicture() async throws {
        let project = await project()
        project.addSubtitle(at: 1, text: "Burnt in")
        #expect(!project.hasVideoChanges, "a subtitle track alone keeps a lossless export possible")
        let plain = project.videoKey
        var style = project.captions.style
        style.burnIn = true
        project.setSubtitleStyle(style, undoName: "Burn In")
        #expect(project.hasVideoChanges)
        #expect(project.videoKey != plain)
        #expect(project.snapshot.renderedTitles.map(\.text) == ["Burnt in"])
    }

    @Test func rippleDeleteMovesCaptions() async throws {
        let project = await project()
        project.addSubtitle(at: 1, text: "gone")
        project.addSubtitle(at: 6, text: "moves")
        project.addChapter(at: 1.5, title: "gone")
        project.addChapter(at: 8, title: "moves")
        project.markIn = Timecode.time(seconds: 0.5)
        project.markOut = Timecode.time(seconds: 3.5)
        project.rippleDelete()
        #expect(project.subtitles.map(\.text) == ["moves"])
        #expect(abs((project.subtitles.first?.start ?? 0) - 3) < 0.05)
        #expect(project.chapters.map(\.title) == ["moves"])
        #expect(abs((project.chapters.first?.time ?? 0) - 5) < 0.05)
    }

    @Test func importsSRTWithinTheVideo() async throws {
        let project = await project()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString).srt")
        defer { try? FileManager.default.removeItem(at: url) }
        let subtitles = [Subtitle(text: "in", start: 1), Subtitle(text: "cut", start: 13, duration: 3),
                         Subtitle(text: "out", start: 20)]
        try SRT.string(subtitles).write(to: url, atomically: true, encoding: .utf8)
        #expect(project.importSubtitles(from: url) == 2)
        #expect(project.subtitles.map(\.text) == ["in", "cut"])
        #expect(abs(project.subtitles[1].end - project.totalDuration.seconds) < 0.01)
    }

    @Test(arguments: [ExportContainer.mov, .mp4])
    func exportAddsSubtitleAndChapterTracks(_ container: ExportContainer) async throws {
        let project = await project()
        project.addSubtitle(at: 1, text: "Hello")
        project.addSubtitle(at: 5, text: "World")
        project.addChapter(at: 0, title: "Opening")
        project.addChapter(at: 10, title: "Bars")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("captions.\(container.fileExtension)")

        try await Exporter.export(project.snapshot, preset: .passthrough, container: container,
                                  extras: MovieExtras(subtitles: project.subtitles, chapters: project.chapters), to: url)

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - project.totalDuration.seconds) < 0.1)
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(try await asset.loadTracks(withMediaType: .audio).count >= 1)

        let subtitleTrack = try #require(try await asset.loadTracks(withMediaType: .subtitle).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: subtitleTrack, outputSettings: nil)
        reader.add(output)
        #expect(reader.startReading())
        var texts: [String] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let block = sample.dataBuffer, sample.totalSampleSize >= 2 else { continue }
            let bytes = try block.dataBytes()
            let length = Int(bytes[0]) << 8 | Int(bytes[1])
            texts.append(String(decoding: bytes[2..<(2 + length)], as: UTF8.self))
        }
        #expect(texts.filter { !$0.isEmpty } == ["Hello", "World"])

        let groups = try await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["und", "en"])
        var titles: [String] = []
        for group in groups {
            if let item = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierTitle).first,
               let title = try await item.load(.stringValue) {
                titles.append(title)
            }
        }
        #expect(titles == ["Opening", "Bars"])
        #expect(abs((groups.last?.timeRange.start.seconds ?? 0) - 10) < 0.05)
    }
}
