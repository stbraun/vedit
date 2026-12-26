import CoreMedia
import Foundation
import Observation

/// The editing session: clips joined end to end in order.
@MainActor
@Observable
final class EditorProject {
    /// A clip's place on the joined timeline.
    struct Segment: Identifiable {
        let clip: Clip
        let start: CMTime
        var id: Clip.ID { clip.id }
        var duration: CMTime { clip.usedDuration }
        var end: CMTime { start + duration }
        var timeRange: CMTimeRange { CMTimeRange(start: start, duration: duration) }

        /// The source time shown at `time` on the joined timeline.
        func sourceTime(at time: CMTime) -> CMTime {
            clip.sourceRange.start + (time - start)
        }
    }

    enum TrimEdge { case start, end }

    /// Changes whenever the joined result changes; playback is rebuilt when it does.
    struct SequenceKey: Equatable {
        var clipIDs: [Clip.ID] = []
        var ranges: [CMTimeRange] = []
        var format: OutputFormat?
        var musicID: MusicTrack.ID?
        var musicLoops = false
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

    private(set) var clips: [Clip] = []
    private(set) var music: MusicTrack?
    private(set) var normalization = Normalization()
    let analyses = AudioAnalysisStore()
    var selectedClipID: Clip.ID?
    private(set) var isLoading = false
    var errorMessage: String?
    var isImporterPresented = false
    /// Whether files picked in the importer replace or extend the project.
    private(set) var importMode: ImportMode = .replace
    var isExportPresented = false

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

    var segments: [Segment] {
        var start = CMTime.zero
        return clips.map { clip in
            defer { start = start + clip.usedDuration }
            return Segment(clip: clip, start: start)
        }
    }

    var totalDuration: CMTime {
        clips.reduce(.zero) { $0 + $1.usedDuration }
    }

    var sequenceKey: SequenceKey {
        SequenceKey(clipIDs: clips.map(\.id), ranges: clips.map(\.sourceRange),
                    format: clips.isEmpty ? nil : outputFormat,
                    musicID: music?.id, musicLoops: music?.loops ?? false)
    }

    var audioKey: AudioKey {
        AudioKey(clips: clips.map(\.audio), ranges: clips.map(\.sourceRange), music: music?.audio,
                 normalization: normalization, analysisRevision: analyses.revision)
    }

    /// Whether any audio differs from the sources, which rules out a lossless export.
    var hasAudioChanges: Bool {
        music != nil || normalization.isEnabled || clips.contains { !$0.audio.isNeutral }
    }

    /// Everything export needs, captured at one moment.
    var snapshot: ProjectSnapshot {
        ProjectSnapshot(clips: clips, music: music, normalization: normalization)
    }

    /// The segment playing at `time` on the joined timeline.
    func segment(at time: CMTime) -> Segment? {
        let all = segments
        return all.first { $0.timeRange.containsTime(time) } ?? (time >= totalDuration ? all.last : nil)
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
            pendingPlayhead = edge == .start ? segment.start : segment.end - segment.clip.frameDuration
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

    // MARK: Audio

    /// Changes a clip's audio settings. Pass `undoName` for a discrete change; for continuous
    /// changes (slider drags) call `registerUndo(_:)` once at the start and pass `nil`.
    func updateAudio(of id: Clip.ID, undoName: String?, _ change: (inout AudioSettings) -> Void) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        var settings = clips[index].audio
        change(&settings)
        guard settings != clips[index].audio else { return }
        if let undoName { recordUndo(undoName) }
        clips[index].audio = settings
    }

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
        Snapshot(clips: clips, selectedClipID: selectedClipID, music: music, normalization: normalization)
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
    }
}

/// The parts of a project that define the joined result.
struct ProjectSnapshot {
    var clips: [Clip]
    var music: MusicTrack?
    var normalization = Normalization()

    var hasAudioChanges: Bool {
        music != nil || normalization.isEnabled || clips.contains { !$0.audio.isNeutral }
    }
}
