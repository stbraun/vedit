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
    }

    /// Changes whenever the picture processing or titles change; only the video composition is
    /// rebuilt when it does.
    struct VideoKey: Equatable {
        var clips: [VideoSettings] = []
        var titles: [TitleOverlay] = []
    }

    /// Changes whenever the audio levels change; only the audio mix is rebuilt when it does.
    struct AudioKey: Equatable {
        var clips: [AudioSettings] = []
        var ranges: [CMTimeRange] = []
        var music: AudioSettings?
        var normalization = Normalization()
        var analysisRevision = 0
    }

    enum ImportMode { case replace, append, music }

    enum InspectorTab: String, CaseIterable, Identifiable {
        case video, audio, text
        var id: String { rawValue }
        var title: String {
            switch self {
            case .video: "Video"
            case .audio: "Audio"
            case .text: "Text"
            }
        }
    }

    private(set) var clips: [Clip] = []
    private(set) var music: MusicTrack?
    private(set) var normalization = Normalization()
    private(set) var titles: [TitleOverlay] = []
    var selectedTitleID: TitleOverlay.ID?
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

    /// Chosen output size; `nil` follows the largest clip.
    var outputSize: OutputSize?
    /// Chosen output frame rate; `nil` follows the largest clip.
    var outputFrameRate: Double?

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
                    speeds: clips.map(\.speed), transitions: clips.map(\.transition))
    }

    var videoKey: VideoKey {
        VideoKey(clips: clips.map(\.video), titles: titles)
    }

    var hasVideoChanges: Bool { snapshot.hasVideoChanges }

    var audioKey: AudioKey {
        AudioKey(clips: clips.map(\.audio), ranges: clips.map(\.sourceRange), music: music?.audio,
                 normalization: normalization, analysisRevision: analyses.revision)
    }

    /// Whether any audio differs from the sources, which rules out a lossless export.
    var hasAudioChanges: Bool { snapshot.hasAudioChanges }

    /// Everything export needs, captured at one moment.
    var snapshot: ProjectSnapshot {
        ProjectSnapshot(clips: clips, music: music, normalization: normalization, titles: titles)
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

    func importPicked(urls: [URL]) async {
        if importMode == .music {
            if let url = urls.first { await setMusic(url: url) }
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
            case .replace, .music:
                clips = loaded
                music = nil
                normalization = Normalization()
                titles = []
                selectedTitleID = nil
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
        clips.remove(at: index)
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
        let clip = clips.remove(at: index)
        clips.insert(clip, at: target)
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
        clips[index].sourceRange = range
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
        trim(id, to: clip.fullRange)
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
        settings.apply(to: &clips[index])
    }

    func updateAudio(of id: Clip.ID, undoName: String?, _ change: (inout AudioSettings) -> Void) {
        updateClip(id, undoName: undoName) { change(&$0.audio) }
    }

    func updateVideo(of id: Clip.ID, undoName: String?, _ change: (inout VideoSettings) -> Void) {
        updateClip(id, undoName: undoName) { change(&$0.video) }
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
    }

    func redo() {
        guard let entry = redoStack.popLast() else { return }
        undoStack.append((entry.name, currentSnapshot))
        restore(entry.snapshot)
    }

    private var currentSnapshot: Snapshot {
        Snapshot(clips: clips, selectedClipID: selectedClipID, music: music, normalization: normalization, titles: titles)
    }

    /// Records the current state for undo, e.g. when a slider drag begins.
    func registerUndo(_ name: String) {
        recordUndo(name)
    }

    private func recordUndo(_ name: String) {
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
        if let id = selectedTitleID, !titles.contains(where: { $0.id == id }) { selectedTitleID = nil }
    }
}

/// The parts of a project that define the joined result.
struct ProjectSnapshot {
    var clips: [Clip]
    var music: MusicTrack?
    var normalization = Normalization()
    var titles: [TitleOverlay] = []

    var hasAudioChanges: Bool {
        music != nil || normalization.isEnabled || clips.contains { !$0.audio.isNeutral || $0.speed != 1 }
            || clips.indices.contains { TimelineLayout.transitionDuration(after: $0, in: clips) > 0 }
    }

    /// Whether the picture differs from the sources (processing, speed, transitions or titles),
    /// which rules out a lossless export.
    var hasVideoChanges: Bool {
        !titles.isEmpty || clips.contains { !$0.video.isNeutral || $0.speed != 1 }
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
