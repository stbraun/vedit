import CoreMedia
import Foundation
import Observation

/// The editing session: clips joined end to end in order.
@MainActor
@Observable
final class EditorProject {
    typealias Segment = TimelineSegment

    enum TrimEdge { case start, end }

    /// Changes whenever the joined result changes; playback is rebuilt when it does.
    struct SequenceKey: Equatable {
        var clipIDs: [Clip.ID] = []
        var ranges: [CMTimeRange] = []
        var format: OutputFormat?
        var musicID: MusicTrack.ID?
        var musicLoops = false
        var speeds: [Double] = []
        var transitions: [Transition?] = []
        var overlays: [OverlayTiming] = []
    }

    /// What of an overlay changes the composition's tracks.
    struct OverlayTiming: Equatable {
        let id: Overlay.ID
        let start: Double
        let range: CMTimeRange
    }

    /// Changes whenever the picture processing or titles change; only the video composition is
    /// rebuilt when it does.
    struct VideoKey: Equatable {
        var clips: [VideoSettings] = []
        var titles: [TitleOverlay] = []
        var overlayLayouts: [OverlayLayout] = []
        var overlayPictures: [VideoSettings] = []
    }

    /// Changes whenever the audio levels change; only the audio mix is rebuilt when it does.
    struct AudioKey: Equatable {
        var clips: [AudioSettings] = []
        var ranges: [CMTimeRange] = []
        var music: AudioSettings?
        var overlays: [AudioSettings] = []
        var normalization = Normalization()
        var analysisRevision = 0
    }

    enum ImportMode { case replace, append, music, overlay }

    enum InspectorTab: String, CaseIterable, Identifiable {
        case video, audio, text, overlays
        var id: String { rawValue }
        var title: String {
            switch self {
            case .video: "Video"
            case .audio: "Audio"
            case .text: "Text"
            case .overlays: "Overlays"
            }
        }
    }

    private(set) var clips: [Clip] = []
    private(set) var music: MusicTrack?
    private(set) var normalization = Normalization()
    private(set) var titles: [TitleOverlay] = []
    /// At most one of a title and an overlay is selected.
    var selectedTitleID: TitleOverlay.ID? {
        didSet { if selectedTitleID != nil { selectedOverlayID = nil } }
    }
    private(set) var overlays: [Overlay] = []
    var selectedOverlayID: Overlay.ID? {
        didSet { if selectedOverlayID != nil { selectedTitleID = nil } }
    }
    /// Timeline seconds where an overlay picked in the importer is placed.
    private var overlayInsertTime = 0.0
    let analyses = AudioAnalysisStore()
    var selectedClipID: Clip.ID?
    private(set) var isLoading = false
    var errorMessage: String?
    var isImporterPresented = false
    /// Whether files picked in the importer replace or extend the project.
    private(set) var importMode: ImportMode = .replace
    var isExportPresented = false
    var inspectorTab: InspectorTab = .video

    /// Where the playhead should go once playback has been rebuilt after an edit.
    var pendingPlayhead: CMTime?

    /// In and out marks on the timeline (for ripple delete); either may be missing.
    var markIn: CMTime?
    var markOut: CMTime?

    /// The marked part of the timeline: In to Out, or to the end / from the start when one is missing.
    var markedRange: CMTimeRange? {
        guard markIn != nil || markOut != nil, !clips.isEmpty else { return nil }
        let start = min(markIn ?? .zero, totalDuration), end = min(markOut ?? totalDuration, totalDuration)
        return end > start ? CMTimeRange(start: start, end: end) : nil
    }

    /// Chosen output size; `nil` follows the largest clip.
    var outputSize: OutputSize? {
        didSet { if outputSize != oldValue { changeCount += 1 } }
    }
    /// Chosen output frame rate; `nil` follows the largest clip.
    var outputFrameRate: Double? {
        didSet { if outputFrameRate != oldValue { changeCount += 1 } }
    }

    /// Where the project was last saved or opened from; nil for a new project.
    private(set) var projectURL: URL?
    /// Edits since the project was opened; undo counts down, so undoing back to the saved state
    /// makes the project clean again.
    private var changeCount = 0
    private var savedChangeCount = 0
    var hasUnsavedChanges: Bool { changeCount != savedChangeCount }
    /// The project's name for the window title.
    var displayName: String { projectURL?.deletingPathExtension().lastPathComponent ?? "Untitled" }

    /// The format preview and export render at.
    var outputFormat: OutputFormat {
        OutputFormat.resolve(for: clips, size: outputSize, frameRate: outputFrameRate)
    }

    var selectedClip: Clip? { clips.first { $0.id == selectedClipID } }
    var selectedIndex: Int? { clips.firstIndex { $0.id == selectedClipID } }
    var isEmpty: Bool { clips.isEmpty }

    var segments: [Segment] { TimelineLayout.segments(clips) }

    var totalDuration: CMTime { segments.last?.end ?? .zero }

    var sequenceKey: SequenceKey {
        SequenceKey(clipIDs: clips.map(\.id), ranges: clips.map(\.sourceRange),
                    format: clips.isEmpty ? nil : outputFormat,
                    musicID: music?.id, musicLoops: music?.loops ?? false,
                    speeds: clips.map(\.speed), transitions: clips.map(\.transition),
                    overlays: overlays.map { OverlayTiming(id: $0.id, start: $0.start, range: $0.clip.sourceRange) })
    }

    var videoKey: VideoKey {
        VideoKey(clips: clips.map(\.video), titles: titles, overlayLayouts: overlays.map(\.layout),
                 overlayPictures: overlays.map(\.clip.video))
    }

    var hasVideoChanges: Bool { snapshot.hasVideoChanges }

    var audioKey: AudioKey {
        AudioKey(clips: clips.map(\.audio), ranges: clips.map(\.sourceRange), music: music?.audio,
                 overlays: overlays.map(\.clip.audio),
                 normalization: normalization, analysisRevision: analyses.revision)
    }

    /// Whether any audio differs from the sources, which rules out a lossless export.
    var hasAudioChanges: Bool { snapshot.hasAudioChanges }

    /// Everything export needs, captured at one moment.
    var snapshot: ProjectSnapshot {
        ProjectSnapshot(clips: clips, music: music, normalization: normalization, titles: titles, overlays: overlays)
    }

    /// The segment playing at `time` on the joined timeline (the incoming one during a transition).
    func segment(at time: CMTime) -> Segment? {
        let all = segments
        return all.last { $0.timeRange.containsTime(time) } ?? (time >= totalDuration ? all.last : nil)
    }

    // MARK: Loading

    func requestImport(_ mode: ImportMode) {
        importMode = mode
        isImporterPresented = true
    }

    /// Files from drag and drop or Finder: start a project when empty, otherwise append.
    func receive(urls: [URL]) async {
        await load(urls, mode: isEmpty ? .replace : .append)
    }

    /// Asks for an overlay file, to be placed at `time` (timeline seconds).
    func requestOverlayImport(at time: Double) {
        overlayInsertTime = time
        requestImport(.overlay)
    }

    func importPicked(urls: [URL]) async {
        if importMode == .music {
            if let url = urls.first { await setMusic(url: url) }
        } else if importMode == .overlay {
            for url in urls { await addOverlay(url: url, at: overlayInsertTime) }
        } else if importMode == .replace, let projectFile = urls.first(where: ProjectFile.isProjectFile) {
            await openProject(at: projectFile)
        } else {
            await load(urls, mode: importMode)
        }
    }

    /// Starts a new project from `urls`.
    func open(urls: [URL]) async {
        await load(urls, mode: .replace)
    }

    func open(url: URL) async {
        await open(urls: [url])
    }

    /// Appends `urls` to the end of the timeline.
    func add(urls: [URL]) async {
        await load(urls, mode: .append)
    }

    private func load(_ urls: [URL], mode: ImportMode) async {
        guard !urls.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }

        var loaded: [Clip] = []
        var failures: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                loaded.append(try await Clip.load(from: url))
            } catch {
                failures.append("“\(url.lastPathComponent)”: \(error.localizedDescription)")
            }
        }

        if !loaded.isEmpty {
            recordUndo(mode == .replace ? "Open" : "Add Clips")
            switch mode {
            case .replace, .music, .overlay:
                projectURL = nil
                clips = loaded
                overlays = []
                selectedOverlayID = nil
                music = nil
                normalization = Normalization()
                titles = []
                selectedTitleID = nil
                markIn = nil
                markOut = nil
                outputSize = nil
                outputFrameRate = nil
            case .append: clips.append(contentsOf: loaded)
            }
            for clip in loaded where clip.hasAudio { analyses.request(clip.url) }
            selectedClipID = loaded.first?.id
        }
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    // MARK: Editing

    func remove(_ id: Clip.ID) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        recordUndo("Remove Clip")
        let old = segments
        clips.remove(at: index)
        remapTitles(from: old)
        if selectedClipID == id {
            selectedClipID = clips.isEmpty ? nil : clips[min(index, clips.count - 1)].id
        }
    }

    /// Moves a clip so that it ends up at `destination` (an index into the resulting order).
    func move(_ id: Clip.ID, to destination: Int) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        let target = max(0, min(destination, clips.count - 1))
        guard target != index else { return }
        recordUndo("Move Clip")
        let old = segments
        let clip = clips.remove(at: index)
        clips.insert(clip, at: target)
        remapTitles(from: old)
    }

    /// Moves the clip one position left (-1) or right (+1).
    func move(_ id: Clip.ID, by offset: Int) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        move(id, to: index + offset)
    }

    func canMove(_ id: Clip.ID?, by offset: Int) -> Bool {
        guard let id, let index = clips.firstIndex(where: { $0.id == id }) else { return false }
        return clips.indices.contains(index + offset)
    }

    // MARK: Trimming

    /// Sets the used part of a clip's source. `range` should come from `Clip.range(_:withStart:)`
    /// or `Clip.range(_:withEnd:)`, which keep it on the frame grid and inside the source.
    /// The playhead moves to the trimmed edge, so the preview shows the new first or last frame.
    func trim(_ id: Clip.ID, to range: CMTimeRange, showing edge: TrimEdge? = nil) {
        guard let index = clips.firstIndex(where: { $0.id == id }), clips[index].sourceRange != range else { return }
        recordUndo("Trim")
        let old = segments
        clips[index].sourceRange = range
        remapTitles(from: old)
        selectedClipID = id
        if let edge, let segment = segments.first(where: { $0.id == id }) {
            let frame = Timecode.time(seconds: segment.clip.frameDuration.seconds / segment.clip.speed)
            pendingPlayhead = edge == .start ? segment.start : segment.end - frame
        }
    }

    /// Cuts off everything before the frame at `time` (timeline time) in the clip under it.
    func trimStart(at time: CMTime) {
        guard let segment = segment(at: time) else { return }
        let clip = segment.clip
        trim(clip.id, to: clip.range(clip.sourceRange, withStart: segment.sourceTime(at: time)), showing: .start)
    }

    /// Cuts off everything after the frame at `time` (timeline time) in the clip under it;
    /// that frame stays the clip's last.
    func trimEnd(at time: CMTime) {
        guard let segment = segment(at: time) else { return }
        let clip = segment.clip
        let end = segment.sourceTime(at: time) + clip.frameDuration
        trim(clip.id, to: clip.range(clip.sourceRange, withEnd: end), showing: .end)
    }

    func resetTrim(_ id: Clip.ID) {
        guard let clip = clips.first(where: { $0.id == id }) else { return }
        trim(id, to: clip.defaultRange)
    }

    // MARK: Project file

    /// The project as saved; media paths are also stored relative to `directory`.
    func projectFile(relativeTo directory: URL?) -> ProjectFile {
        ProjectFile(
            clips: clips.map { ProjectFile.ClipEntry($0, projectDirectory: directory) },
            music: music.map { ProjectFile.MusicEntry(media: .init($0.url, projectDirectory: directory),
                                                      audio: $0.audio, loops: $0.loops) },
            normalization: normalization,
            titles: titles,
            overlays: overlays.map { ProjectFile.OverlayEntry(id: $0.id, clip: .init($0.clip, projectDirectory: directory),
                                                              start: $0.start, layout: $0.layout) },
            outputSize: outputSize,
            outputFrameRate: outputFrameRate)
    }

    /// Writes the project to `url` and makes it the project's file.
    func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(projectFile(relativeTo: url.deletingLastPathComponent())).write(to: url, options: .atomic)
        projectURL = url
        savedChangeCount = changeCount
    }

    /// Replaces the project with the one saved at `url`. Media that can't be found is left out
    /// and reported; undo history starts afresh.
    func openProject(at url: URL) async {
        isLoading = true
        defer { isLoading = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file: ProjectFile
        do {
            let data = try Data(contentsOf: url)
            guard let decoded = try? JSONDecoder().decode(ProjectFile.self, from: data) else {
                // Tell a newer format apart from a damaged or foreign file.
                struct Header: Decodable { let format: String; let version: Int }
                if let header = try? JSONDecoder().decode(Header.self, from: data), header.format == "VEdit project",
                   header.version > ProjectFile.currentVersion {
                    throw ProjectFileError.newerVersion(header.version)
                }
                throw ProjectFileError.notAProject
            }
            file = decoded
        } catch {
            errorMessage = "“\(url.lastPathComponent)”: \(error.localizedDescription)"
            return
        }

        let directory = url.deletingLastPathComponent()
        var problems: [String] = []
        func load(_ entry: ProjectFile.ClipEntry) async -> Clip? {
            guard let mediaURL = entry.media.resolve(projectDirectory: directory) else {
                problems.append("“\(entry.media.fileName)” is missing (\(entry.media.path))")
                return nil
            }
            do {
                var clip = try await Clip.load(from: mediaURL)
                entry.apply(to: &clip)
                return clip
            } catch {
                problems.append("“\(entry.media.fileName)”: \(error.localizedDescription)")
                return nil
            }
        }

        var loadedClips: [Clip] = []
        for entry in file.clips {
            if let clip = await load(entry) { loadedClips.append(clip) }
        }
        var loadedMusic: MusicTrack?
        if let entry = file.music {
            if let mediaURL = entry.media.resolve(projectDirectory: directory) {
                do {
                    var track = try await MusicTrack.load(from: mediaURL)
                    track.audio = entry.audio
                    track.loops = entry.loops
                    loadedMusic = track
                } catch {
                    problems.append("“\(entry.media.fileName)”: \(error.localizedDescription)")
                }
            } else {
                problems.append("“\(entry.media.fileName)” is missing (\(entry.media.path))")
            }
        }
        var loadedOverlays: [Overlay] = []
        for entry in file.overlays {
            guard let clip = await load(entry.clip) else { continue }
            var overlay = Overlay(id: entry.id, clip: clip, start: entry.start)
            overlay.clip.audio = entry.clip.audio
            overlay.layout = entry.layout
            loadedOverlays.append(overlay)
        }

        clips = loadedClips
        music = loadedMusic
        normalization = file.normalization
        titles = file.titles
        overlays = loadedOverlays
        outputSize = file.outputSize
        outputFrameRate = file.outputFrameRate
        selectedClipID = clips.first?.id
        selectedTitleID = nil
        selectedOverlayID = nil
        markIn = nil
        markOut = nil
        clampTimedItems()
        undoStack.removeAll()
        redoStack.removeAll()
        projectURL = url
        changeCount = 0
        // With media missing the project differs from its file: saving is worth offering.
        savedChangeCount = problems.isEmpty ? 0 : Int.min
        pendingPlayhead = .zero
        for clip in clips + overlays.map(\.clip) where clip.hasAudio { analyses.request(clip.url) }
        if let music { analyses.request(music.url) }
        errorMessage = problems.isEmpty ? nil
            : "Some media could not be opened and was left out:\n" + problems.joined(separator: "\n")
    }

    /// Treats the current state as dealt with (saved, or the user chose not to save it).
    func markChangesHandled() {
        savedChangeCount = changeCount
    }

    /// Starts an empty, untitled project.
    func newProject() {
        clips = []
        music = nil
        normalization = Normalization()
        titles = []
        overlays = []
        selectedClipID = nil
        selectedTitleID = nil
        selectedOverlayID = nil
        markIn = nil
        markOut = nil
        outputSize = nil
        outputFrameRate = nil
        undoStack.removeAll()
        redoStack.removeAll()
        projectURL = nil
        changeCount = 0
        savedChangeCount = 0
        errorMessage = nil
    }

    /// Keeps titles and overlays inside the timeline (after media went missing, say).
    private func clampTimedItems() {
        let total = totalDuration.seconds
        for index in titles.indices {
            let duration = min(max(titles[index].duration, TitleOverlay.minDuration), max(total, TitleOverlay.minDuration))
            titles[index].duration = duration
            titles[index].start = min(max(titles[index].start, 0), max(total - duration, 0))
        }
        for index in overlays.indices {
            overlays[index].start = min(max(overlays[index].start, 0), max(total - Overlay.minDuration, 0))
            let room = total - overlays[index].start
            if overlays[index].duration > room, room >= Overlay.minDuration {
                overlays[index].clip.sourceRange.duration = Timecode.time(seconds: room)
            }
        }
    }

    // MARK: Split and ripple edits

    /// Splits the clip under `time` (timeline time) into two clips at the nearest frame. The left
    /// part keeps the fade-ins, the right part the fade-outs and the transition to the next clip.
    /// Returns false when `time` is less than a frame from the clip's edges.
    @discardableResult
    func split(at time: CMTime) -> Bool {
        guard let segment = segment(at: time),
              let index = clips.firstIndex(where: { $0.id == segment.id }) else { return false }
        let clip = segment.clip
        let cut = clip.snappedToFrame(segment.sourceTime(at: time))
        guard cut - clip.sourceRange.start >= clip.frameDuration,
              clip.sourceRange.end - cut >= clip.frameDuration else { return false }
        recordUndo("Split Clip")
        let old = segments
        let (left, right) = Self.split(clip, keeping: CMTimeRange(start: clip.sourceRange.start, end: cut),
                                       and: CMTimeRange(start: cut, end: clip.sourceRange.end))
        clips[index] = left
        clips.insert(right, at: index + 1)
        selectedClipID = right.id
        selectedTitleID = nil
        remapTitles(from: old)
        return true
    }

    /// The two pieces of `clip` showing `first` and `second` of its source; the second is a new clip.
    private static func split(_ clip: Clip, keeping first: CMTimeRange, and second: CMTimeRange) -> (Clip, Clip) {
        var left = clip, right = clip
        right.id = UUID()
        left.sourceRange = first
        right.sourceRange = second
        left.transition = nil
        left.video.fadeOut = 0
        left.audio.fadeOut = 0
        right.video.fadeIn = 0
        right.audio.fadeIn = 0
        return (left, right)
    }

    /// Inserts a copy of the clip (with all its settings) right after it.
    func duplicate(_ id: Clip.ID) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        recordUndo("Duplicate Clip")
        let old = segments
        var copy = clips[index]
        copy.id = UUID()
        clips.insert(copy, at: index + 1)
        selectedClipID = copy.id
        remapTitles(from: old)
    }

    func setMarkIn(_ time: CMTime) {
        markIn = time
        if let markOut, markOut <= time { self.markOut = nil }
    }

    func setMarkOut(_ time: CMTime) {
        markOut = time
        if let markIn, markIn >= time { self.markIn = nil }
    }

    func clearMarks() {
        markIn = nil
        markOut = nil
    }

    /// Removes `range` of the timeline (by default the marked range) and closes the gap: clips
    /// inside it are removed, clips crossing its edges are trimmed or split. Titles entirely inside
    /// are removed; later ones move left with their clips.
    func rippleDelete(_ range: CMTimeRange? = nil) {
        guard let range = range ?? markedRange, range.duration > .zero, !clips.isEmpty else { return }
        let old = segments
        var result: [Clip] = []
        var changed = false
        for segment in old {
            let clip = segment.clip
            let cutStart = max(range.start, segment.start), cutEnd = min(range.end, segment.end)
            guard cutEnd > cutStart else {
                result.append(clip)
                continue
            }
            changed = true
            let sourceA = cutStart == segment.start ? clip.sourceRange.start : clip.snappedToFrame(segment.sourceTime(at: cutStart))
            let sourceB = cutEnd == segment.end ? clip.sourceRange.end : clip.snappedToFrame(segment.sourceTime(at: cutEnd))
            let before = CMTimeRange(start: clip.sourceRange.start, end: sourceA)
            let after = CMTimeRange(start: sourceB, end: clip.sourceRange.end)
            let keepsBefore = before.duration >= clip.frameDuration, keepsAfter = after.duration >= clip.frameDuration
            switch (keepsBefore, keepsAfter) {
            case (true, true):
                let (left, right) = Self.split(clip, keeping: before, and: after)
                result += [left, right]
            case (true, false):
                var left = clip
                left.sourceRange = before
                result.append(left)
            case (false, true):
                var right = clip
                right.sourceRange = after
                result.append(right)
            case (false, false):
                break
            }
        }
        guard changed else { return }
        recordUndo("Ripple Delete")
        titles.removeAll { $0.start >= range.start.seconds - 1e-6 && $0.end <= range.end.seconds + 1e-6 }
        clips = result
        remapTitles(from: old)
        if let id = selectedClipID, !clips.contains(where: { $0.id == id }) {
            selectedClipID = segment(at: range.start)?.id ?? clips.last?.id
        }
        if let id = selectedTitleID, !titles.contains(where: { $0.id == id }) { selectedTitleID = nil }
        clearMarks()
        pendingPlayhead = min(range.start, totalDuration)
    }

    /// Moves titles along with the picture under them after the clips changed (trim, move, split,
    /// delete, speed, transitions). A title keeps its length unless part of what it covered was
    /// removed; one whose clip was removed lands where that clip used to start.
    private func remapTitles(from old: [Segment]) {
        guard !titles.isEmpty || !overlays.isEmpty, !old.isEmpty else { return }
        let new = segments
        let total = max(totalDuration.seconds, 0)

        func contains(_ segment: Segment, _ source: Double) -> Bool {
            let range = segment.clip.sourceRange
            return source >= range.start.seconds - 1e-9 && source < range.end.seconds
        }
        func map(_ seconds: Double) -> Double {
            let time = Timecode.time(seconds: seconds)
            guard let segment = old.last(where: { $0.timeRange.containsTime(time) }) ?? old.last else { return seconds }
            let source = segment.sourceTime(at: min(time, segment.end)).seconds
            let sameFile = new.filter { $0.clip.url == segment.clip.url }
            if let target = sameFile.first(where: { $0.id == segment.id && contains($0, source) })
                ?? sameFile.first(where: { contains($0, source) }) {
                return target.timelineTime(forSource: source)
            }
            if let target = new.first(where: { $0.id == segment.id }) {
                let range = target.clip.sourceRange
                return target.timelineTime(forSource: min(max(source, range.start.seconds), range.end.seconds))
            }
            let survivor = old.dropFirst(segment.index + 1).lazy.compactMap { next in new.first { $0.id == next.id } }.first
            return survivor?.start.seconds ?? total
        }

        for index in overlays.indices {
            let overlay = overlays[index]
            let start = min(max(map(overlay.start), 0), max(total - Overlay.minDuration, 0))
            overlays[index].start = start
            // Cut off where the video now ends.
            let room = total - start
            if overlay.duration > room, room >= Overlay.minDuration {
                overlays[index].clip.sourceRange.duration = Timecode.time(seconds: room)
            }
        }

        for index in titles.indices {
            let title = titles[index]
            let start = map(title.start)
            let span = map(max(title.end - 1e-4, title.start)) + 1e-4 - start
            var duration = title.duration
            if span > 0, span < duration - 1e-3 { duration = max(span, TitleOverlay.minDuration) }
            duration = min(duration, max(total, TitleOverlay.minDuration))
            titles[index].start = min(max(start, 0), max(total - duration, 0))
            titles[index].duration = duration
        }
    }

    // MARK: Clip settings

    /// Changes a clip's speed, transition, video or audio settings. Pass `undoName` for a discrete
    /// change; for continuous changes (slider drags) call `registerUndo(_:)` once at the start and
    /// pass `nil`. Trimming and ordering have their own methods.
    func updateClip(_ id: Clip.ID, undoName: String?, _ change: (inout ClipSettings) -> Void) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        var settings = ClipSettings(clips[index])
        change(&settings)
        settings.speed = min(max(settings.speed, Speed.range.lowerBound), Speed.range.upperBound)
        guard settings != ClipSettings(clips[index]) else { return }
        if let undoName { recordUndo(undoName) }
        let old = segments
        let movesTimeline = settings.speed != clips[index].speed || settings.transition != clips[index].transition
        settings.apply(to: &clips[index])
        if movesTimeline { remapTitles(from: old) }
    }

    func updateAudio(of id: Clip.ID, undoName: String?, _ change: (inout AudioSettings) -> Void) {
        updateClip(id, undoName: undoName) { change(&$0.audio) }
    }

    func updateVideo(of id: Clip.ID, undoName: String?, _ change: (inout VideoSettings) -> Void) {
        updateClip(id, undoName: undoName) { change(&$0.video) }
    }

    // MARK: Overlays

    var selectedOverlay: Overlay? { overlays.first { $0.id == selectedOverlayID } }

    /// Loads `url` (image or movie) as an overlay starting at `time` (timeline seconds), cut off
    /// where the video ends, and selects it.
    func addOverlay(url: URL, at time: Double) async {
        guard !clips.isEmpty else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let clip: Clip
        do {
            clip = try await Clip.load(from: url)
        } catch {
            errorMessage = "“\(url.lastPathComponent)”: \(error.localizedDescription)"
            return
        }
        let total = totalDuration.seconds
        guard total >= Overlay.minDuration else { return }
        var overlay = Overlay(clip: clip, start: min(max(time, 0), total - Overlay.minDuration))
        let size = outputFormat.size
        let outputAspect = Double(size.width) / Double(max(size.height, 1))
        overlay.layout.apply(clip.isStill ? .topRight : .bottomRight, aspect: clip.aspectRatio, outputAspect: outputAspect)
        let room = total - overlay.start
        if overlay.duration > room {
            overlay.clip.sourceRange.duration = Timecode.time(seconds: room)
        }
        if clip.hasAudio { analyses.request(clip.url) }
        recordUndo("Add Overlay")
        overlays.append(overlay)
        selectedOverlayID = overlay.id
        selectedTitleID = nil
        errorMessage = nil
    }

    /// Changes an overlay; undo works as for `updateClip(_:undoName:_:)`. Its timing is kept inside
    /// the video and its source, and the layout inside sensible limits.
    func updateOverlay(_ id: Overlay.ID, undoName: String?, _ change: (inout Overlay) -> Void) {
        guard let index = overlays.firstIndex(where: { $0.id == id }) else { return }
        let original = overlays[index]
        var overlay = original
        change(&overlay)
        overlay.clip.speed = 1
        overlay.clip.transition = nil

        let total = max(totalDuration.seconds, Overlay.minDuration)
        let minimum = Timecode.time(seconds: Overlay.minDuration)
        var range = overlay.clip.sourceRange
        let full = overlay.clip.fullRange
        range.start = min(max(range.start, .zero), full.end - minimum)
        range.duration = min(max(range.duration, minimum), full.end - range.start)
        overlay.start = min(max(overlay.start, 0), total - Overlay.minDuration)
        let room = Timecode.time(seconds: total - overlay.start)
        if range.duration > room { range.duration = max(room, minimum) }
        overlay.clip.sourceRange = range

        var layout = overlay.layout
        layout.width = min(max(layout.width, OverlayLayout.widthRange.lowerBound), OverlayLayout.widthRange.upperBound)
        layout.centerX = min(max(layout.centerX, 0), 1)
        layout.centerY = min(max(layout.centerY, 0), 1)
        layout.opacity = min(max(layout.opacity, 0), 1)
        layout.fadeIn = max(layout.fadeIn, 0)
        layout.fadeOut = max(layout.fadeOut, 0)
        overlay.layout = layout

        guard overlay.start != original.start || overlay.layout != original.layout
                || overlay.clip.sourceRange != original.clip.sourceRange || overlay.clip.audio != original.clip.audio
                || overlay.clip.video != original.clip.video
        else { return }
        if let undoName { recordUndo(undoName) }
        overlays[index] = overlay
    }

    func removeOverlay(_ id: Overlay.ID) {
        guard let index = overlays.firstIndex(where: { $0.id == id }) else { return }
        recordUndo("Remove Overlay")
        overlays.remove(at: index)
        if selectedOverlayID == id { selectedOverlayID = nil }
    }

    /// Moves an overlay one step up (+1, drawn later) or down (-1) in the stacking order.
    func restack(_ id: Overlay.ID, by offset: Int) {
        guard let index = overlays.firstIndex(where: { $0.id == id }), overlays.indices.contains(index + offset) else { return }
        recordUndo(offset > 0 ? "Bring Forward" : "Send Backward")
        overlays.swapAt(index, index + offset)
    }

    // MARK: Titles

    var selectedTitle: TitleOverlay? { titles.first { $0.id == selectedTitleID } }

    /// Adds a 3-second title at `time` (timeline seconds), shortened to fit the video, and selects it.
    @discardableResult
    func addTitle(at time: Double, text: String = "Title") -> TitleOverlay.ID? {
        let total = totalDuration.seconds
        guard total > TitleOverlay.minDuration else { return nil }
        let start = min(max(time, 0), total - TitleOverlay.minDuration)
        recordUndo("Add Title")
        let title = TitleOverlay(text: text, start: start, duration: min(3, total - start))
        titles.append(title)
        selectedTitleID = title.id
        return title.id
    }

    /// Changes a title; undo works as for `updateClip(_:undoName:_:)`. Timing is kept inside the video.
    func updateTitle(_ id: TitleOverlay.ID, undoName: String?, _ change: (inout TitleOverlay) -> Void) {
        guard let index = titles.firstIndex(where: { $0.id == id }) else { return }
        var title = titles[index]
        change(&title)
        let total = max(totalDuration.seconds, TitleOverlay.minDuration)
        title.duration = min(max(title.duration, TitleOverlay.minDuration), total)
        title.start = min(max(title.start, 0), total - title.duration)
        title.size = min(max(title.size, TitleOverlay.sizeRange.lowerBound), TitleOverlay.sizeRange.upperBound)
        guard title != titles[index] else { return }
        if let undoName { recordUndo(undoName) }
        titles[index] = title
    }

    func removeTitle(_ id: TitleOverlay.ID) {
        guard let index = titles.firstIndex(where: { $0.id == id }) else { return }
        recordUndo("Remove Title")
        titles.remove(at: index)
        if selectedTitleID == id { selectedTitleID = nil }
    }

    // MARK: Audio

    func setMusic(url: URL) async {
        isLoading = true
        defer { isLoading = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let track = try await MusicTrack.load(from: url)
            recordUndo(music == nil ? "Add Music" : "Replace Music")
            music = track
            analyses.request(url)
        } catch {
            errorMessage = "“\(url.lastPathComponent)”: \(error.localizedDescription)"
        }
    }

    func removeMusic() {
        guard music != nil else { return }
        recordUndo("Remove Music")
        music = nil
    }

    /// Changes the music track's settings; undo works as for `updateAudio(of:undoName:_:)`.
    func updateMusic(undoName: String?, _ change: (inout MusicTrack) -> Void) {
        guard var track = music else { return }
        change(&track)
        guard track.audio != music?.audio || track.loops != music?.loops else { return }
        if let undoName { recordUndo(undoName) }
        music = track
    }

    func setNormalization(_ value: Normalization) {
        guard value != normalization else { return }
        recordUndo("Normalization")
        normalization = value
    }

    /// Normalization gain (dB) currently applied to a clip; 0 while its audio is being analyzed.
    func normalizationGainDB(for clip: Clip) -> Double {
        AudioLevels.normalizationGainDB(analyses.analysis(for: clip.url), range: clip.sourceRange,
                                        normalization: normalization)
    }

    func normalizationGainDB(for music: MusicTrack) -> Double {
        AudioLevels.normalizationGainDB(analyses.analysis(for: music.url),
                                        range: CMTimeRange(start: .zero, duration: music.duration),
                                        normalization: normalization)
    }

    // MARK: Undo

    private struct Snapshot {
        let clips: [Clip]
        let selectedClipID: Clip.ID?
        let music: MusicTrack?
        let normalization: Normalization
        let titles: [TitleOverlay]
        let overlays: [Overlay]
    }

    private var undoStack: [(name: String, snapshot: Snapshot)] = []
    private var redoStack: [(name: String, snapshot: Snapshot)] = []
    private static let undoLimit = 100

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var undoActionName: String? { undoStack.last?.name }
    var redoActionName: String? { redoStack.last?.name }

    func undo() {
        guard let entry = undoStack.popLast() else { return }
        redoStack.append((entry.name, currentSnapshot))
        restore(entry.snapshot)
        changeCount -= 1
    }

    func redo() {
        guard let entry = redoStack.popLast() else { return }
        undoStack.append((entry.name, currentSnapshot))
        restore(entry.snapshot)
        changeCount += 1
    }

    private var currentSnapshot: Snapshot {
        Snapshot(clips: clips, selectedClipID: selectedClipID, music: music, normalization: normalization, titles: titles,
                 overlays: overlays)
    }

    /// Records the current state for undo, e.g. when a slider drag begins.
    func registerUndo(_ name: String) {
        recordUndo(name)
    }

    private func recordUndo(_ name: String) {
        // The saved state was undone and is now dropped from redo: it can't be reached again.
        if changeCount < savedChangeCount { savedChangeCount = Int.min }
        changeCount += 1
        undoStack.append((name, currentSnapshot))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func restore(_ snapshot: Snapshot) {
        clips = snapshot.clips
        selectedClipID = snapshot.selectedClipID
        music = snapshot.music
        normalization = snapshot.normalization
        titles = snapshot.titles
        overlays = snapshot.overlays
        if let id = selectedTitleID, !titles.contains(where: { $0.id == id }) { selectedTitleID = nil }
        if let id = selectedOverlayID, !overlays.contains(where: { $0.id == id }) { selectedOverlayID = nil }
    }
}

/// The parts of a project that define the joined result.
struct ProjectSnapshot {
    var clips: [Clip]
    var music: MusicTrack?
    var normalization = Normalization()
    var titles: [TitleOverlay] = []
    var overlays: [Overlay] = []

    var hasAudioChanges: Bool {
        music != nil || normalization.isEnabled || clips.contains { !$0.audio.isNeutral || $0.speed != 1 }
            || overlays.contains(where: \.isAudible)
            || clips.indices.contains { TimelineLayout.transitionDuration(after: $0, in: clips) > 0 }
    }

    /// Whether the picture differs from the sources (processing, speed, transitions or titles),
    /// which rules out a lossless export.
    var hasVideoChanges: Bool {
        !titles.isEmpty || !overlays.isEmpty || clips.contains { !$0.video.isNeutral || $0.speed != 1 }
            || clips.indices.contains { TimelineLayout.transitionDuration(after: $0, in: clips) > 0 }
    }
}

/// The settings of a clip that `EditorProject.updateClip` may change.
struct ClipSettings: Equatable {
    var audio: AudioSettings
    var video: VideoSettings
    var speed: Double
    var transition: Transition?

    init(_ clip: Clip) {
        audio = clip.audio
        video = clip.video
        speed = clip.speed
        transition = clip.transition
    }

    func apply(to clip: inout Clip) {
        clip.audio = audio
        clip.video = video
        clip.speed = speed
        clip.transition = transition
    }
}
