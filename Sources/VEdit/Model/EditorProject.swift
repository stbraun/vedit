import AVFoundation
import Observation
import UniformTypeIdentifiers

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
        var speedRamps: [SpeedRamp?] = []
        var transitions: [Transition?] = []
        var overlays: [OverlayTiming] = []
        /// The media played (changes when a clip is reversed) and freeze-frame lengths.
        var media: [URL] = []
        var freezes: [Double?] = []
        var voiceOvers: [OverlayTiming] = []
        var audioCuts: [Double?] = []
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
        var voiceOvers: [AudioSettings] = []
        var ducking = Ducking()
    }

    enum ImportMode { case replace, append, music, overlay, voiceOver, bin }

    enum InspectorTab: String, CaseIterable, Identifiable {
        case video, audio, text, overlays, subtitles
        var id: String { rawValue }
        var title: String {
            switch self {
            case .video: "Video"
            case .audio: "Audio"
            case .text: "Text"
            case .overlays: "Overlays"
            case .subtitles: "Subtitles"
            }
        }
    }

    private(set) var clips: [Clip] = []
    private(set) var music: MusicTrack?
    private(set) var normalization = Normalization()
    private(set) var titles: [TitleOverlay] = []
    /// At most one of a title, an overlay and a subtitle is selected.
    var selectedTitleID: TitleOverlay.ID? {
        didSet { if selectedTitleID != nil { selectedOverlayID = nil; selectedSubtitleID = nil; selectedVoiceOverID = nil } }
    }
    private(set) var overlays: [Overlay] = []
    /// Subtitles, chapter markers and the subtitle look.
    private(set) var captions = Captions()
    var subtitles: [Subtitle] { captions.subtitles }
    var chapters: [Chapter] { captions.chapters }
    /// Notes pinned to moments of the timeline (for the editor only; never exported).
    private(set) var markers: [Marker] = []
    var selectedSubtitleID: Subtitle.ID? {
        didSet { if selectedSubtitleID != nil { selectedTitleID = nil; selectedOverlayID = nil; selectedVoiceOverID = nil } }
    }
    /// Narration on its own lane, and how the other sound makes room for it.
    private(set) var voiceOvers: [VoiceOver] = []
    private(set) var ducking = Ducking()
    var selectedVoiceOverID: VoiceOver.ID? {
        didSet {
            if selectedVoiceOverID != nil { selectedTitleID = nil; selectedOverlayID = nil; selectedSubtitleID = nil }
        }
    }
    var selectedOverlayID: Overlay.ID? {
        didSet { if selectedOverlayID != nil { selectedTitleID = nil; selectedSubtitleID = nil; selectedVoiceOverID = nil } }
    }
    /// Timeline seconds where an overlay or voice-over picked in the importer is placed.
    private var overlayInsertTime = 0.0
    let analyses = AudioAnalysisStore()
    /// The clip the inspector shows; always part of `selectedClipIDs`.
    var selectedClipID: Clip.ID? {
        didSet {
            if let id = selectedClipID {
                if !selectedClipIDs.contains(id) { selectedClipIDs = [id] }
            } else {
                selectedClipIDs = []
            }
        }
    }
    /// All selected clips (⌘-click or ⇧-click on the timeline adds to it).
    private(set) var selectedClipIDs: Set<Clip.ID> = []
    /// Set while the preview asks for a subject to follow (see `requestFollow(_:)`).
    var followRequest: FollowTarget?
    /// Settings taken with Copy Clip Settings.
    private(set) var copiedClipSettings: ClipSettings?
    /// Media imported into the project (the media bin), kept when it is no longer used on the
    /// timeline. Media in use is always listed too (see `mediaBin`).
    private(set) var binURLs: [URL] = []
    private(set) var isLoading = false
    /// Longer background work the window shows with a progress bar (e.g. reversing a clip).
    struct Activity: Equatable {
        var message: String
        /// 0...1, or nil while unknown.
        var progress: Double?
    }
    /// Set by long operations, including those in extensions (EditorProject+Motion).
    var activity: Activity?
    var errorMessage: String?
    var isImporterPresented = false
    /// Whether files picked in the importer replace or extend the project.
    private(set) var importMode: ImportMode = .replace
    var isExportPresented = false
    var isGIFExportPresented = false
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
        didSet { if outputSize != oldValue { changeCount += 1; revision += 1 } }
    }
    /// Chosen output frame rate; `nil` follows the largest clip.
    var outputFrameRate: Double? {
        didSet { if outputFrameRate != oldValue { changeCount += 1; revision += 1 } }
    }
    /// Goes up with every change, undo and redo (unlike `changeCount`, never back): autosave
    /// writes when it differs from the revision it wrote last.
    private(set) var revision = 0
    /// Called with the project file after it was opened or saved (for Open Recent).
    @ObservationIgnored var onProjectFileUsed: ((URL) -> Void)?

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
                    speeds: clips.map(\.speed), speedRamps: clips.map(\.speedRamp), transitions: clips.map(\.transition),
                    overlays: overlays.map { OverlayTiming(id: $0.id, start: $0.start, range: $0.clip.sourceRange) },
                    media: clips.map(\.asset.url), freezes: clips.map(\.freezeDuration),
                    voiceOvers: voiceOvers.map { OverlayTiming(id: $0.id, start: $0.start, range: $0.sourceRange) },
                    audioCuts: clips.map(\.audioCutOffset))
    }

    var videoKey: VideoKey {
        VideoKey(clips: clips.map(\.video), titles: snapshot.renderedTitles, overlayLayouts: overlays.map(\.layout),
                 overlayPictures: overlays.map(\.clip.video))
    }

    var hasVideoChanges: Bool { snapshot.hasVideoChanges }

    var audioKey: AudioKey {
        AudioKey(clips: clips.map(\.audio), ranges: clips.map(\.sourceRange), music: music?.audio,
                 overlays: overlays.map(\.clip.audio),
                 normalization: normalization, analysisRevision: analyses.revision,
                 voiceOvers: voiceOvers.map(\.audio), ducking: ducking)
    }

    /// Whether any audio differs from the sources, which rules out a lossless export.
    var hasAudioChanges: Bool { snapshot.hasAudioChanges }

    /// Everything export needs, captured at one moment.
    var snapshot: ProjectSnapshot {
        ProjectSnapshot(clips: clips, music: music, normalization: normalization, titles: titles, overlays: overlays,
                        captions: captions, voiceOvers: voiceOvers, ducking: ducking)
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
        } else if importMode == .voiceOver {
            var time = overlayInsertTime
            for url in urls {
                if let added = await addVoiceOver(url: url, at: time) { time = added.end }
            }
        } else if importMode == .bin {
            addToBin(urls)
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
            case .replace, .music, .overlay, .voiceOver, .bin:
                projectURL = nil
                clips = loaded
                overlays = []
                selectedOverlayID = nil
                music = nil
                normalization = Normalization()
                titles = []
                selectedTitleID = nil
                captions = Captions()
                markers = []
                selectedSubtitleID = nil
                voiceOvers = []
                ducking = Ducking()
                selectedVoiceOverID = nil
                markIn = nil
                markOut = nil
                outputSize = nil
                outputFrameRate = nil
            case .append: clips.append(contentsOf: loaded)
            }
            if mode == .replace { binURLs = [] }
            for clip in loaded { remember(clip.url) }
            for clip in loaded where clip.hasAudio { analyses.request(clip.url) }
            selectedClipID = loaded.first?.id
        }
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    // MARK: Selection

    /// The selected clips in timeline order.
    var selectedClips: [Clip] { clips.filter { selectedClipIDs.contains($0.id) } }

    /// Selects a clip: alone, toggled in or out of the selection (⌘-click, `toggling`), or with
    /// every clip between it and the current one (⇧-click, `extending`).
    func selectClip(_ id: Clip.ID, toggling: Bool = false, extending: Bool = false) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        selectedTitleID = nil
        selectedOverlayID = nil
        selectedSubtitleID = nil
        selectedVoiceOverID = nil
        if extending, let anchor = selectedIndex {
            let range = min(anchor, index)...max(anchor, index)
            selectedClipIDs.formUnion(clips[range].map(\.id))
            selectedClipID = id
        } else if toggling, selectedClipID != nil {
            if selectedClipIDs.contains(id) {
                selectedClipIDs.remove(id)
                if selectedClipID == id { selectedClipID = clips.first { selectedClipIDs.contains($0.id) }?.id }
            } else {
                selectedClipIDs.insert(id)
                selectedClipID = id
            }
        } else {
            selectedClipIDs = [id]
            selectedClipID = id
        }
    }

    func selectAllClips() {
        guard let first = clips.first else { return }
        selectedClipIDs = Set(clips.map(\.id))
        if selectedClipID == nil { selectedClipID = first.id }
    }

    /// Removes all selected clips in one step.
    func removeSelectedClips() {
        let ids = selectedClipIDs
        guard !ids.isEmpty else { return }
        guard ids.count > 1, let first = selectedIndex ?? clips.firstIndex(where: { ids.contains($0.id) }) else {
            if let id = selectedClipID { remove(id) }
            return
        }
        recordUndo("Remove Clips")
        let old = segments
        let firstIndex = clips.firstIndex { ids.contains($0.id) } ?? first
        clips.removeAll { ids.contains($0.id) }
        remapTitles(from: old)
        selectedClipID = clips.isEmpty ? nil : clips[min(firstIndex, clips.count - 1)].id
    }

    /// Moves the clips in `ids` together, in their order, so the first lands at `destination`
    /// (an index into the order without them).
    func move(_ ids: Set<Clip.ID>, to destination: Int) {
        let moving = clips.filter { ids.contains($0.id) }
        guard !moving.isEmpty else { return }
        var rest = clips.filter { !ids.contains($0.id) }
        rest.insert(contentsOf: moving, at: max(0, min(destination, rest.count)))
        guard rest.map(\.id) != clips.map(\.id) else { return }
        recordUndo(moving.count == 1 ? "Move Clip" : "Move Clips")
        let old = segments
        clips = rest
        remapTitles(from: old)
    }

    /// Moves the selected clips one place left (-1) or right (+1), together.
    func moveSelection(by offset: Int) {
        guard canMoveSelection(by: offset) else { return }
        let ids = selectedClipIDs
        let first = clips.firstIndex { ids.contains($0.id) }!
        move(ids, to: first + offset)
    }

    func canMoveSelection(by offset: Int) -> Bool {
        let indices = clips.indices.filter { selectedClipIDs.contains(clips[$0].id) }
        guard let first = indices.first, let last = indices.last else { return false }
        // A scattered selection is first gathered; it can always move then.
        if last - first + 1 != indices.count { return true }
        return offset < 0 ? first > 0 : last < clips.count - 1
    }

    // MARK: Copy and paste clip settings

    /// Which settings Paste Clip Settings applies.
    enum PastedSettings: String, CaseIterable, Identifiable {
        case all, picture, sound, speed
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "All Settings"
            case .picture: "Picture"
            case .sound: "Sound"
            case .speed: "Speed"
            }
        }
    }

    /// Takes the settings of clip `id` (the selected clip when nil) for Paste Clip Settings.
    func copyClipSettings(from id: Clip.ID? = nil) {
        guard let clip = id.flatMap({ id in clips.first { $0.id == id } }) ?? selectedClip else { return }
        copiedClipSettings = ClipSettings(clip)
    }

    var canPasteClipSettings: Bool { copiedClipSettings != nil && !selectedClipIDs.isEmpty }

    /// Applies the copied settings to every selected clip, in one undo step. The transition goes
    /// with All Settings, except onto the last clip.
    func pasteClipSettings(_ part: PastedSettings = .all) {
        guard let copied = copiedClipSettings else { return }
        let targets = clips.indices.filter { selectedClipIDs.contains(clips[$0].id) }
        var changed = clips
        for index in targets {
            var settings = ClipSettings(changed[index])
            switch part {
            case .all:
                settings.audio = copied.audio
                settings.video = copied.video
                settings.speed = copied.speed
                settings.speedRamp = copied.speedRamp
                if index < clips.count - 1 { settings.transition = copied.transition }
            case .picture: settings.video = copied.video
            case .sound: settings.audio = copied.audio
            case .speed:
                settings.speed = copied.speed
                settings.speedRamp = copied.speedRamp
            }
            settings.apply(to: &changed[index])
        }
        guard changed.map(ClipSettings.init) != clips.map(ClipSettings.init) else { return }
        recordUndo(part == .all ? "Paste Clip Settings" : "Paste \(part.title) Settings")
        let old = segments
        clips = changed
        remapTitles(from: old)
    }

    // MARK: Media bin

    /// The media bin: imported media first, then any media in use that isn't in it (older projects).
    var mediaBin: [URL] {
        var seen = Set<URL>()
        return (binURLs + usedMediaURLs).filter { seen.insert($0.standardizedFileURL).inserted }
    }

    /// Media used by clips, overlays, music and voice-overs.
    var usedMediaURLs: [URL] {
        clips.map(\.url) + overlays.map(\.clip.url) + (music.map { [$0.url] } ?? []) + voiceOvers.map(\.url)
    }

    /// Bin media that nothing uses (saved with the project so the bin survives).
    private var unusedBinURLs: [URL] {
        let used = Set(usedMediaURLs.map(\.standardizedFileURL))
        return binURLs.filter { !used.contains($0.standardizedFileURL) }
    }

    func isInUse(_ url: URL) -> Bool {
        usedMediaURLs.contains { $0.standardizedFileURL == url.standardizedFileURL }
    }

    /// Whether `url` can go into the bin: a movie, an image or an audio file.
    static func isBinMedia(_ url: URL) -> Bool {
        if Clip.isSupported(url) { return true }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return MusicTrack.supportedTypes.contains { type.conforms(to: $0) }
    }

    /// Adds files to the media bin without placing them on the timeline.
    func addToBin(_ urls: [URL]) {
        let new = urls.filter { url in
            Self.isBinMedia(url) && !mediaBin.contains { $0.standardizedFileURL == url.standardizedFileURL }
        }
        let unsupported = urls.filter { !Self.isBinMedia($0) }
        if !new.isEmpty {
            recordUndo("Import Media")
            binURLs.append(contentsOf: new)
        }
        errorMessage = unsupported.isEmpty ? nil
            : "Not a movie, image or audio file:\n" + unsupported.map { "“\($0.lastPathComponent)”" }.joined(separator: "\n")
    }

    /// Takes unused media out of the bin.
    func removeFromBin(_ url: URL) {
        guard !isInUse(url), let index = binURLs.firstIndex(where: { $0.standardizedFileURL == url.standardizedFileURL })
        else { return }
        recordUndo("Remove from Bin")
        binURLs.remove(at: index)
    }

    /// Keeps media that was placed in the project in the bin (part of the current undo step).
    private func remember(_ url: URL) {
        guard !binURLs.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) else { return }
        binURLs.append(url)
    }

    /// Loads `urls` as clips and inserts them before the clip at `index` (the end when past it).
    func insert(urls: [URL], at index: Int) async {
        guard index < clips.count else { return await add(urls: urls) }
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
            recordUndo(loaded.count == 1 ? "Insert Clip" : "Insert Clips")
            let old = segments
            clips.insert(contentsOf: loaded, at: max(index, 0))
            remapTitles(from: old)
            for clip in loaded {
                remember(clip.url)
                if clip.hasAudio { analyses.request(clip.url) }
            }
            selectedClipID = loaded.first?.id
        }
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    /// Inserts `urls` at the clip boundary nearest to `time` (timeline time).
    func insert(urls: [URL], near time: CMTime) async {
        await insert(urls: urls, at: insertionIndex(near: time))
    }

    /// The clip boundary nearest to `time`: the index a clip inserted there gets.
    func insertionIndex(near time: CMTime) -> Int {
        let all = segments
        guard let index = all.firstIndex(where: { $0.timeRange.containsTime(time) }) else {
            return time <= .zero ? 0 : all.count
        }
        let segment = all[index]
        return time - segment.start < segment.end - time ? index : index + 1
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

    /// Applies a roll, slip or slide edit as one undo step. Titles and other timed items stay
    /// with the pictures under them, except for a slip, which keeps every clip where it is.
    func apply(_ proposal: TrimProposal, undoName: String, keepsItemsInPlace: Bool = false) {
        let changed = proposal.ranges.filter { id, range in clips.contains { $0.id == id && $0.sourceRange != range } }
        guard !changed.isEmpty else { return }
        recordUndo(undoName)
        let old = segments
        for index in clips.indices {
            if let range = changed[clips[index].id] { clips[index].sourceRange = range }
        }
        if !keepsItemsInPlace { remapTitles(from: old) }
    }

    /// Cuts off everything before the frame at `time` (timeline time) in the clip under it.
    func trimStart(at time: CMTime) {
        guard let segment = segment(at: time), !segment.clip.isFreezeFrame else { return }
        let clip = segment.clip
        trim(clip.id, to: clip.range(clip.sourceRange, withStart: segment.sourceTime(at: time)), showing: .start)
    }

    /// Cuts off everything after the frame at `time` (timeline time) in the clip under it;
    /// that frame stays the clip's last.
    func trimEnd(at time: CMTime) {
        guard let segment = segment(at: time), !segment.clip.isFreezeFrame else { return }
        let clip = segment.clip
        let end = segment.sourceTime(at: time) + clip.frameDuration
        trim(clip.id, to: clip.range(clip.sourceRange, withEnd: end), showing: .end)
    }

    func resetTrim(_ id: Clip.ID) {
        guard let clip = clips.first(where: { $0.id == id }), !clip.isFreezeFrame else { return }
        trim(id, to: clip.defaultRange)
    }

    /// Shows each photo in `ids` for `seconds` on the timeline (to the nearest frame), in one undo
    /// step. Movies and freeze frames are left alone. The photo's used part keeps its start, unless
    /// its movie is too short for that.
    func setPhotoLength(_ seconds: Double, for ids: Set<Clip.ID>) {
        let length = min(max(seconds, Clip.photoLengthRange.lowerBound), Clip.photoLengthRange.upperBound)
        var changed = clips
        for index in clips.indices where ids.contains(clips[index].id) && clips[index].isPhoto {
            let clip = clips[index]
            let used = min(max(clip.snappedToFrame(Timecode.time(seconds: length * clip.rate)), clip.frameDuration), clip.duration)
            changed[index].sourceRange = CMTimeRange(start: min(clip.sourceRange.start, clip.duration - used), duration: used)
        }
        guard changed.map(\.sourceRange) != clips.map(\.sourceRange) else { return }
        recordUndo("Photo Length")
        let old = segments
        clips = changed
        remapTitles(from: old)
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
            outputFrameRate: outputFrameRate,
            captions: captions.isEmpty && captions.style == SubtitleStyle() ? nil : captions,
            voiceOvers: voiceOvers.isEmpty ? nil : voiceOvers.map {
                ProjectFile.VoiceOverEntry(id: $0.id, media: .init($0.url, projectDirectory: directory), start: $0.start,
                                           sourceStart: .init($0.sourceRange.start),
                                           sourceDuration: .init($0.sourceRange.duration), audio: $0.audio,
                                           isDetachedSound: $0.isDetachedSound ? true : nil)
            },
            ducking: ducking == Ducking() ? nil : ducking,
            markers: markers.isEmpty ? nil : markers,
            bin: unusedBinURLs.isEmpty ? nil : unusedBinURLs.map { .init($0, projectDirectory: directory) })
    }

    /// Writes the project to `url` and makes it the project's file.
    func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(projectFile(relativeTo: url.deletingLastPathComponent())).write(to: url, options: .atomic)
        projectURL = url
        savedChangeCount = changeCount
        onProjectFileUsed?(url)
    }

    /// The project as JSON for autosave: media paths relative to the project's own folder.
    func autosaveData() throws -> Data {
        try JSONEncoder().encode(projectFile(relativeTo: projectURL?.deletingLastPathComponent()))
    }

    /// Replaces the project with the one saved at `url`. Media that can't be found is left out
    /// and reported; undo history starts afresh.
    func openProject(at url: URL) async {
        if await loadProject(at: url, mediaDirectory: url.deletingLastPathComponent(), projectURL: url, isRecovery: false) {
            onProjectFileUsed?(url)
        }
    }

    /// Restores an autosaved copy (after a crash). It belongs to `originalURL` (nil for an
    /// untitled project) and counts as unsaved.
    func recoverProject(from url: URL, originalURL: URL?) async {
        await loadProject(at: url, mediaDirectory: originalURL?.deletingLastPathComponent(), projectURL: originalURL,
                          isRecovery: true)
    }

    /// Loads a project file; relative media paths are resolved against `mediaDirectory`.
    /// Returns false when the file couldn't be read at all.
    @discardableResult
    private func loadProject(at url: URL, mediaDirectory: URL?, projectURL: URL?, isRecovery: Bool) async -> Bool {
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
            return false
        }

        let directory = mediaDirectory
        var problems: [String] = []
        func load(_ entry: ProjectFile.ClipEntry) async -> Clip? {
            guard let mediaURL = entry.media.resolve(projectDirectory: directory) else {
                problems.append("“\(entry.media.fileName)” is missing (\(entry.media.path))")
                return nil
            }
            do {
                var clip = try await Clip.load(from: mediaURL)
                if entry.reversed == true, !clip.isStill {
                    activity = Activity(message: "Reversing “\(clip.name)”…", progress: nil)
                    defer { activity = nil }
                    let url = try await ReversedMovie.movie(for: clip.url, asset: clip.sourceAsset)
                    clip = clip.reversing(with: AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
                }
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

        var loadedVoiceOvers: [VoiceOver] = []
        for entry in file.voiceOvers ?? [] {
            guard let mediaURL = entry.media.resolve(projectDirectory: directory) else {
                problems.append("“\(entry.media.fileName)” is missing (\(entry.media.path))")
                continue
            }
            do {
                var voiceOver = try await VoiceOver.load(from: mediaURL, id: entry.id, start: entry.start)
                voiceOver.sourceRange = CMTimeRange(start: entry.sourceStart.cmTime, duration: entry.sourceDuration.cmTime)
                    .intersection(CMTimeRange(start: .zero, duration: voiceOver.fileDuration))
                voiceOver.audio = entry.audio
                voiceOver.isDetachedSound = entry.isDetachedSound ?? false
                loadedVoiceOvers.append(voiceOver)
            } catch {
                problems.append("“\(entry.media.fileName)”: \(error.localizedDescription)")
            }
        }

        clips = loadedClips
        music = loadedMusic
        voiceOvers = loadedVoiceOvers
        ducking = file.ducking ?? Ducking()
        // Unused bin media that went missing is simply dropped.
        binURLs = (file.bin ?? []).compactMap { $0.resolve(projectDirectory: directory) }
        selectedVoiceOverID = nil
        normalization = file.normalization
        titles = file.titles
        overlays = loadedOverlays
        captions = file.captions ?? Captions()
        markers = (file.markers ?? []).sorted { $0.time < $1.time }
        selectedSubtitleID = nil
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
        self.projectURL = projectURL
        changeCount = 0
        revision += 1
        // With media missing the project differs from its file: saving is worth offering. A
        // recovered project hasn't been saved at all.
        savedChangeCount = problems.isEmpty && !isRecovery ? 0 : Int.min
        pendingPlayhead = .zero
        for clip in clips + overlays.map(\.clip) where clip.hasAudio { analyses.request(clip.url) }
        for voiceOver in voiceOvers { analyses.request(voiceOver.url) }
        if let music { analyses.request(music.url) }
        errorMessage = problems.isEmpty ? nil
            : "Some media could not be opened and was left out:\n" + problems.joined(separator: "\n")
        return true
    }

    /// Treats the current state as dealt with (saved, or the user chose not to save it).
    func markChangesHandled() {
        savedChangeCount = changeCount
    }

    /// Starts an empty, untitled project.
    func newProject() {
        clips = []
        binURLs = []
        music = nil
        normalization = Normalization()
        titles = []
        overlays = []
        captions = Captions()
        markers = []
        voiceOvers = []
        ducking = Ducking()
        selectedVoiceOverID = nil
        selectedClipID = nil
        selectedTitleID = nil
        selectedOverlayID = nil
        selectedSubtitleID = nil
        markIn = nil
        markOut = nil
        outputSize = nil
        outputFrameRate = nil
        undoStack.removeAll()
        redoStack.removeAll()
        projectURL = nil
        changeCount = 0
        savedChangeCount = 0
        revision += 1
        errorMessage = nil
    }

    /// Keeps titles and overlays inside the timeline (after media went missing, say).
    private func clampTimedItems() {
        let total = totalDuration.seconds
        for index in captions.subtitles.indices {
            let duration = min(max(captions.subtitles[index].duration, Subtitle.minDuration), max(total, Subtitle.minDuration))
            captions.subtitles[index].duration = duration
            captions.subtitles[index].start = min(max(captions.subtitles[index].start, 0), max(total - duration, 0))
        }
        for index in captions.chapters.indices {
            captions.chapters[index].time = min(max(captions.chapters[index].time, 0), max(total, 0))
        }
        for index in markers.indices {
            markers[index].time = min(max(markers[index].time, 0), max(total, 0))
        }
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
        guard !clip.isFreezeFrame else { return false }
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
        if let ramp = clip.speedRamp {
            // Each piece keeps its part of the ramp.
            let range = clip.sourceRange, duration = max(range.duration.seconds, 1e-9)
            let cut = (second.start - range.start).seconds / duration
            left.speedRamp = ramp.slice(0...cut)
            right.speedRamp = ramp.slice(cut...1)
        }
        left.transition = nil
        left.audioCutOffset = nil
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
            if let freeze = clip.freezeDuration {
                // A freeze frame gets shorter by what is cut from it.
                let remaining = freeze - (cutEnd - cutStart).seconds
                if remaining >= Clip.freezeRange.lowerBound {
                    var shortened = clip
                    shortened.freezeDuration = remaining
                    result.append(shortened)
                }
                continue
            }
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
        captions.subtitles.removeAll { $0.start >= range.start.seconds - 1e-6 && $0.end <= range.end.seconds + 1e-6 }
        captions.chapters.removeAll { $0.time >= range.start.seconds - 1e-6 && $0.time < range.end.seconds - 1e-6 }
        markers.removeAll { $0.time >= range.start.seconds - 1e-6 && $0.time < range.end.seconds - 1e-6 }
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
        guard !titles.isEmpty || !overlays.isEmpty || !captions.isEmpty || !voiceOvers.isEmpty || !markers.isEmpty,
              !old.isEmpty else { return }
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

        for index in captions.subtitles.indices {
            let subtitle = captions.subtitles[index]
            let start = map(subtitle.start)
            let span = map(max(subtitle.end - 1e-4, subtitle.start)) + 1e-4 - start
            var duration = subtitle.duration
            if span > 0, span < duration - 1e-3 { duration = max(span, Subtitle.minDuration) }
            duration = min(duration, max(total, Subtitle.minDuration))
            captions.subtitles[index].start = min(max(start, 0), max(total - duration, 0))
            captions.subtitles[index].duration = duration
        }
        for index in captions.chapters.indices {
            captions.chapters[index].time = min(max(map(captions.chapters[index].time), 0), total)
        }
        for index in markers.indices {
            markers[index].time = min(max(map(markers[index].time), 0), total)
        }
        for index in voiceOvers.indices {
            voiceOvers[index].start = min(max(map(voiceOvers[index].start), 0), max(total - VoiceOver.minDuration, 0))
        }
    }

    // MARK: Freeze frame and reverse

    /// Holds the frame under `time` (timeline time) for `duration` seconds: the clip is split
    /// there and a freeze frame inserted between the parts (before or after the clip when `time`
    /// is at one of its edges). Returns the freeze frame's id.
    @discardableResult
    func freezeFrame(at time: CMTime, duration: Double = 2) -> Clip.ID? {
        guard let segment = segment(at: time),
              let index = clips.firstIndex(where: { $0.id == segment.id }) else { return nil }
        let clip = segment.clip
        var frameStart = clip.snappedToFrame(segment.sourceTime(at: min(time, segment.end)))
        frameStart = min(max(frameStart, clip.sourceRange.start), clip.sourceRange.end - clip.frameDuration)
        var freeze = clip
        freeze.id = UUID()
        freeze.sourceRange = CMTimeRange(start: frameStart, duration: clip.frameDuration)
        freeze.freezeDuration = min(max(duration, Clip.freezeRange.lowerBound), Clip.freezeRange.upperBound)
        freeze.speed = 1
        freeze.transition = nil
        freeze.video.fadeIn = 0
        freeze.video.fadeOut = 0
        freeze.audio = AudioSettings()

        recordUndo("Freeze Frame")
        let old = segments
        if clip.isFreezeFrame {
            clips.insert(freeze, at: index + 1)
        } else if frameStart - clip.sourceRange.start < clip.frameDuration {
            clips.insert(freeze, at: index)
        } else if clip.sourceRange.end - (frameStart + clip.frameDuration) < clip.frameDuration {
            clips.insert(freeze, at: index + 1)
        } else {
            // The frame shown stays the last of the left part and the first of the right part.
            let (left, right) = Self.split(clip, keeping: CMTimeRange(start: clip.sourceRange.start, end: frameStart),
                                           and: CMTimeRange(start: frameStart, end: clip.sourceRange.end))
            clips[index] = left
            clips.insert(contentsOf: [freeze, right], at: index + 1)
        }
        selectedClipID = freeze.id
        selectedTitleID = nil
        selectedOverlayID = nil
        remapTitles(from: old)
        pendingPlayhead = segments.first { $0.id == freeze.id }?.start
        return freeze.id
    }

    /// Plays a clip backwards (or forwards again). The reversed copy is written first, with
    /// progress shown in the window; the clip keeps showing the same part of its source.
    func setReversed(_ id: Clip.ID, _ reversed: Bool) async {
        guard let clip = clips.first(where: { $0.id == id }), clip.isReversed != reversed, !clip.isStill else { return }
        var reversedAsset: AVURLAsset?
        if reversed {
            activity = Activity(message: "Reversing “\(clip.name)”…", progress: 0)
            defer { activity = nil }
            do {
                let url = try await ReversedMovie.movie(for: clip.url, asset: clip.sourceAsset) { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, self.activity != nil else { return }
                        self.activity?.progress = fraction
                    }
                }
                reversedAsset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            } catch {
                errorMessage = "“\(clip.name)”: \(error.localizedDescription)"
                return
            }
        }
        // The clip may have changed or gone while the copy was written.
        guard let index = clips.firstIndex(where: { $0.id == id }), clips[index].isReversed != reversed else { return }
        recordUndo(reversed ? "Reverse Clip" : "Play Forward")
        clips[index] = clips[index].reversing(with: reversedAsset)
    }

    // MARK: Auto subtitles

    /// Recognizes the speech in the timeline (on this Mac) and adds it as subtitles, replacing
    /// the existing ones if asked. Returns how many were added, nil on failure.
    @discardableResult
    func addAutoSubtitles(locale: Locale, replacing: Bool) async -> Int? {
        guard !isEmpty else { return nil }
        activity = Activity(message: "Preparing the sound for speech recognition…", progress: nil)
        defer { activity = nil }
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("VEdit-speech-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: audio) }
        let words: [AutoSubtitles.Word]
        do {
            try await AutoSubtitles.writeSpeechAudio(of: snapshot, analyses: analyses, to: audio)
            activity = Activity(message: "Recognizing speech…", progress: 0)
            words = try await AutoSubtitles.words(in: audio, locale: locale) { fraction in
                Task { @MainActor [weak self] in
                    guard let self, self.activity != nil else { return }
                    self.activity?.progress = fraction
                }
            }
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
        let total = totalDuration.seconds
        let new = AutoSubtitles.subtitles(from: words).compactMap { subtitle -> Subtitle? in
            guard subtitle.start < total - Subtitle.minDuration else { return nil }
            var subtitle = subtitle
            subtitle.duration = min(subtitle.duration, total - subtitle.start)
            return subtitle
        }
        guard !new.isEmpty else {
            errorMessage = AutoSubtitles.TranscriptionError.noSpeech.localizedDescription
            return 0
        }
        recordUndo("Auto Subtitles")
        captions.subtitles = (replacing ? [] : captions.subtitles) + new
        captions.subtitles.sort { $0.start < $1.start }
        selectedSubtitleID = new.first?.id
        return new.count
    }

    // MARK: Scene detection

    /// Finds the hard cuts in a clip and splits it there (one undo step). Returns the number of
    /// pieces added, or nil when detection failed or was not possible.
    @discardableResult
    func splitAtSceneCuts(_ id: Clip.ID, sensitivity: Double = SceneDetector.defaultSensitivity) async -> Int? {
        guard let clip = clips.first(where: { $0.id == id }), !clip.isStill, !clip.isFreezeFrame else { return nil }
        activity = Activity(message: "Finding scene cuts in “\(clip.name)”…", progress: 0)
        defer { activity = nil }
        let cuts: [Double]
        do {
            cuts = try await SceneDetector.cuts(in: clip.asset, range: clip.sourceRange, sensitivity: sensitivity) { fraction in
                Task { @MainActor [weak self] in
                    guard let self, self.activity != nil else { return }
                    self.activity?.progress = fraction
                }
            }
        } catch {
            errorMessage = "“\(clip.name)”: \(error.localizedDescription)"
            return nil
        }
        // The clip may have changed while it was analyzed.
        guard let index = clips.firstIndex(where: { $0.id == id }), clips[index].sourceRange == clip.sourceRange else {
            return nil
        }
        let range = clip.sourceRange
        let times = cuts.map { clip.snappedToFrame(Timecode.time(seconds: $0)) }
            .filter { $0 - range.start >= clip.frameDuration && range.end - $0 >= clip.frameDuration }
        guard !times.isEmpty else { return 0 }
        recordUndo("Split at Scene Cuts")
        let old = segments
        var pieces: [Clip] = []
        var rest = clips[index]
        for cut in times {
            let (left, right) = Self.split(rest, keeping: CMTimeRange(start: rest.sourceRange.start, end: cut),
                                           and: CMTimeRange(start: cut, end: rest.sourceRange.end))
            pieces.append(left)
            rest = right
        }
        pieces.append(rest)
        clips.replaceSubrange(index...index, with: pieces)
        selectedClipID = pieces.first?.id
        remapTitles(from: old)
        return pieces.count - 1
    }

    // MARK: Clip settings

    /// Changes a clip's speed, transition, video or audio settings. Pass `undoName` for a discrete
    /// change; for continuous changes (slider drags) call `registerUndo(_:)` once at the start and
    /// pass `nil`. Trimming and ordering have their own methods.
    func updateClip(_ id: Clip.ID, undoName: String?, _ change: (inout ClipSettings) -> Void) {
        updateClips([id], undoName: undoName, change)
    }

    /// Like `updateClip`, for several clips in one undo step. `change` runs once per clip, on that
    /// clip's own settings: set only what the user touched, so that the rest stays as it is.
    func updateClips(_ ids: Set<Clip.ID>, undoName: String?, _ change: (inout ClipSettings) -> Void) {
        var changed = clips
        var hasChanges = false, movesTimeline = false
        for index in clips.indices where ids.contains(clips[index].id) {
            let before = ClipSettings(clips[index])
            var settings = before
            change(&settings)
            settings.speed = min(max(settings.speed, Speed.range.lowerBound), Speed.range.upperBound)
            if let freeze = settings.freezeDuration {
                settings.freezeDuration = min(max(freeze, Clip.freezeRange.lowerBound), Clip.freezeRange.upperBound)
            }
            settings.apply(to: &changed[index])
            let after = ClipSettings(changed[index])
            guard after != before else { continue }
            hasChanges = true
            if after.speed != before.speed || after.transition != before.transition
                || after.freezeDuration != before.freezeDuration || after.speedRamp != before.speedRamp {
                movesTimeline = true
            }
        }
        guard hasChanges else { return }
        if let undoName { recordUndo(undoName) }
        let old = segments
        clips = changed
        if movesTimeline { remapTitles(from: old) }
    }

    /// The value all clips in `ids` have in common, or nil when they differ.
    func commonValue<Value: Equatable>(of ids: Set<Clip.ID>, _ value: (Clip) -> Value) -> Value? {
        let values = clips.lazy.filter { ids.contains($0.id) }.map(value)
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    /// The clips in `ids` that can have a transition to a next clip: all but the timeline's last.
    func clipsWithNext(in ids: Set<Clip.ID>) -> [Clip] {
        clips.dropLast().filter { ids.contains($0.id) }
    }

    /// Turns pan and zoom on or off. Clips that already move keep their movement; clips with
    /// picture keyframes are left out, since the keyframes set their framing.
    func setPanAndZoom(_ isOn: Bool, for ids: Set<Clip.ID>) {
        updateClips(ids, undoName: isOn ? "Pan and Zoom" : "No Pan and Zoom") { settings in
            guard settings.video.animation == nil else { return }
            settings.video.motion = isOn ? settings.video.motion ?? Motion() : nil
        }
    }

    /// Sets the transition to the next clip (nil for a cut). Existing transitions keep their length.
    func setTransition(_ kind: Transition.Kind?, for ids: Set<Clip.ID>) {
        updateClips(Set(clipsWithNext(in: ids).map(\.id)), undoName: "Transition") { settings in
            settings.transition = kind.map { Transition(kind: $0, duration: settings.transition?.duration ?? 1) }
        }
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
        remember(url)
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
        if let frames = layout.keyframes {
            layout.keyframes = frames.map { frame in
                var frame = frame
                frame.width = min(max(frame.width, OverlayLayout.widthRange.lowerBound), OverlayLayout.widthRange.upperBound)
                frame.centerX = min(max(frame.centerX, 0), 1)
                frame.centerY = min(max(frame.centerY, 0), 1)
                frame.opacity = min(max(frame.opacity, 0), 1)
                frame.time = max(frame.time, 0)
                return frame
            }.sorted { $0.time < $1.time }
            if layout.keyframes?.isEmpty == true { layout.keyframes = nil }
        }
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

    /// Adds a shape (drawn like a title) at `time` and selects it.
    @discardableResult
    func addShape(at time: Double, kind: ShapeGraphic.Kind = .rectangle) -> TitleOverlay.ID? {
        let total = totalDuration.seconds
        guard total > TitleOverlay.minDuration else { return nil }
        let start = min(max(time, 0), total - TitleOverlay.minDuration)
        recordUndo("Add Shape")
        var title = TitleOverlay(text: "", start: start, duration: min(3, total - start))
        title.shape = ShapeGraphic(kind: kind, height: kind == .arrow ? 0.1 : 0.2)
        let accent = RGBColor.accentBlue
        if kind != .arrow { title.red = 1; title.green = 0.85; title.blue = 0.1 } else {
            title.red = accent.red; title.green = accent.green; title.blue = accent.blue
        }
        title.showsBackground = false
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

    // MARK: Voice-overs

    var selectedVoiceOver: VoiceOver? { voiceOvers.first { $0.id == selectedVoiceOverID } }

    /// Asks for audio files to place as voice-overs at `time` (timeline seconds), one after the other.
    func requestVoiceOverImport(at time: Double) {
        overlayInsertTime = time
        requestImport(.voiceOver)
    }

    /// Places an audio file (or a movie's sound) as a voice-over at `time`, cut off where the
    /// video ends, and selects it.
    @discardableResult
    func addVoiceOver(url: URL, at time: Double, undoName: String = "Add Voice-over") async -> VoiceOver? {
        let total = totalDuration.seconds
        guard total >= VoiceOver.minDuration else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var voiceOver: VoiceOver
        do {
            voiceOver = try await VoiceOver.load(from: url, start: min(max(time, 0), total - VoiceOver.minDuration))
        } catch {
            errorMessage = "“\(url.lastPathComponent)”: \(error.localizedDescription)"
            return nil
        }
        let room = total - voiceOver.start
        if voiceOver.duration > room { voiceOver.sourceRange.duration = Timecode.time(seconds: room) }
        recordUndo(undoName)
        voiceOvers.append(voiceOver)
        remember(url)
        selectedVoiceOverID = voiceOver.id
        analyses.request(url)
        errorMessage = nil
        return voiceOver
    }

    /// Changes a voice-over; undo works as for `updateClip(_:undoName:_:)`. Its timing is kept
    /// inside the video and the file.
    /// Adds a clip's detached sound and mutes the clip, in one undo step.
    func insertDetachedSound(_ voiceOver: VoiceOver, mutingClip id: Clip.ID) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        recordUndo("Detach Audio")
        // Split edits stay: they still decide where the neighbours' sound starts and ends.
        clips[index].audio.isMuted = true
        voiceOvers.append(voiceOver)
        selectedVoiceOverID = voiceOver.id
        analyses.request(voiceOver.url)
    }

    func updateVoiceOver(_ id: VoiceOver.ID, undoName: String?, _ change: (inout VoiceOver) -> Void) {
        guard let index = voiceOvers.firstIndex(where: { $0.id == id }) else { return }
        let old = voiceOvers[index]
        var voiceOver = old
        change(&voiceOver)
        let total = totalDuration.seconds
        let minimum = Timecode.time(seconds: VoiceOver.minDuration)
        var range = voiceOver.sourceRange.intersection(CMTimeRange(start: .zero, duration: voiceOver.fileDuration))
        if range.duration < minimum {
            range = CMTimeRange(start: min(range.start, voiceOver.fileDuration - minimum), duration: minimum)
        }
        voiceOver.sourceRange = range
        voiceOver.start = min(max(voiceOver.start, 0), max(total - VoiceOver.minDuration, 0))
        let room = Timecode.time(seconds: max(total - voiceOver.start, VoiceOver.minDuration))
        if voiceOver.sourceRange.duration > room { voiceOver.sourceRange.duration = room }
        voiceOver.audio.gainDB = min(max(voiceOver.audio.gainDB, AudioSettings.gainRange.lowerBound),
                                     AudioSettings.gainRange.upperBound)
        guard voiceOver.start != old.start || voiceOver.sourceRange != old.sourceRange || voiceOver.audio != old.audio
        else { return }
        if let undoName { recordUndo(undoName) }
        voiceOvers[index] = voiceOver
    }

    func removeVoiceOver(_ id: VoiceOver.ID) {
        guard let index = voiceOvers.firstIndex(where: { $0.id == id }) else { return }
        recordUndo("Remove Voice-over")
        voiceOvers.remove(at: index)
        if selectedVoiceOverID == id { selectedVoiceOverID = nil }
    }

    func setDucking(_ value: Ducking, undoName: String?) {
        var value = value
        value.amountDB = min(max(value.amountDB, Ducking.amountRange.lowerBound), Ducking.amountRange.upperBound)
        value.ramp = min(max(value.ramp, Ducking.rampRange.lowerBound), Ducking.rampRange.upperBound)
        guard value != ducking else { return }
        if let undoName { recordUndo(undoName) }
        ducking = value
    }

    // MARK: Subtitles and chapters

    var selectedSubtitle: Subtitle? { subtitles.first { $0.id == selectedSubtitleID } }

    /// Adds a subtitle at `time` (timeline seconds), up to 2 seconds long, and selects it.
    @discardableResult
    func addSubtitle(at time: Double, text: String = "Subtitle") -> Subtitle.ID? {
        let total = totalDuration.seconds
        guard total > Subtitle.minDuration else { return nil }
        let start = min(max(time, 0), total - Subtitle.minDuration)
        // Up to the next subtitle, so they don't overlap.
        let next = subtitles.map(\.start).filter { $0 > start + 1e-6 }.min() ?? total
        let duration = max(min(2, next - start, total - start), Subtitle.minDuration)
        recordUndo("Add Subtitle")
        // One already showing at `start` ends there (subtitling while watching).
        if let index = subtitles.firstIndex(where: { $0.start < start - 1e-6 && $0.end > start + 1e-6 }),
           start - subtitles[index].start >= Subtitle.minDuration {
            captions.subtitles[index].duration = start - subtitles[index].start
        }
        let subtitle = Subtitle(text: text, start: start, duration: duration)
        captions.subtitles.append(subtitle)
        captions.subtitles.sort { $0.start < $1.start }
        selectedSubtitleID = subtitle.id
        return subtitle.id
    }

    /// Changes a subtitle; undo works as for `updateTitle`. Timing is kept inside the video.
    func updateSubtitle(_ id: Subtitle.ID, undoName: String?, _ change: (inout Subtitle) -> Void) {
        guard let index = subtitles.firstIndex(where: { $0.id == id }) else { return }
        var subtitle = subtitles[index]
        change(&subtitle)
        let total = max(totalDuration.seconds, Subtitle.minDuration)
        subtitle.duration = min(max(subtitle.duration, Subtitle.minDuration), total)
        subtitle.start = min(max(subtitle.start, 0), total - subtitle.duration)
        guard subtitle != subtitles[index] else { return }
        if let undoName { recordUndo(undoName) }
        captions.subtitles[index] = subtitle
        captions.subtitles.sort { $0.start < $1.start }
    }

    func removeSubtitle(_ id: Subtitle.ID) {
        guard let index = subtitles.firstIndex(where: { $0.id == id }) else { return }
        recordUndo("Remove Subtitle")
        captions.subtitles.remove(at: index)
        if selectedSubtitleID == id { selectedSubtitleID = nil }
    }

    func removeAllSubtitles() {
        guard !subtitles.isEmpty else { return }
        recordUndo("Remove All Subtitles")
        captions.subtitles = []
        selectedSubtitleID = nil
    }

    /// Adds the subtitles of an SRT file, shifted by `offset` seconds; those past the end of the
    /// video are left out, the last one cut off at the end. Returns how many were added.
    @discardableResult
    func importSubtitles(from url: URL, offset: Double = 0) -> Int {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            let total = totalDuration.seconds
            let parsed = try SRT.parse(text).compactMap { subtitle -> Subtitle? in
                var subtitle = subtitle
                subtitle.start += offset
                guard subtitle.start < total - Subtitle.minDuration, subtitle.end > 0 else { return nil }
                if subtitle.start < 0 {
                    subtitle.duration += subtitle.start
                    subtitle.start = 0
                }
                subtitle.duration = max(min(subtitle.duration, total - subtitle.start), Subtitle.minDuration)
                return subtitle
            }
            guard !parsed.isEmpty else {
                errorMessage = "“\(url.lastPathComponent)”: none of its subtitles fall within the video."
                return 0
            }
            recordUndo("Import Subtitles")
            captions.subtitles += parsed
            captions.subtitles.sort { $0.start < $1.start }
            selectedSubtitleID = parsed.first?.id
            return parsed.count
        } catch {
            errorMessage = "“\(url.lastPathComponent)”: \(error.localizedDescription)"
            return 0
        }
    }

    func setSubtitleStyle(_ style: SubtitleStyle, undoName: String?) {
        var style = style
        style.size = min(max(style.size, SubtitleStyle.sizeRange.lowerBound), SubtitleStyle.sizeRange.upperBound)
        guard style != captions.style else { return }
        if let undoName { recordUndo(undoName) }
        captions.style = style
    }

    /// Adds a chapter marker at `time` (timeline seconds), or returns the one already there.
    @discardableResult
    func addChapter(at time: Double, title: String? = nil) -> Chapter.ID? {
        guard !isEmpty else { return nil }
        let time = min(max(time, 0), totalDuration.seconds)
        if let existing = chapters.first(where: { abs($0.time - time) < 0.01 }) { return existing.id }
        recordUndo("Add Chapter")
        let chapter = Chapter(title: title ?? "Chapter \(chapters.count + 1)", time: time)
        captions.chapters.append(chapter)
        captions.chapters.sort { $0.time < $1.time }
        return chapter.id
    }

    func updateChapter(_ id: Chapter.ID, undoName: String?, _ change: (inout Chapter) -> Void) {
        guard let index = chapters.firstIndex(where: { $0.id == id }) else { return }
        var chapter = chapters[index]
        change(&chapter)
        chapter.time = min(max(chapter.time, 0), totalDuration.seconds)
        guard chapter != chapters[index] else { return }
        if let undoName { recordUndo(undoName) }
        captions.chapters[index] = chapter
        captions.chapters.sort { $0.time < $1.time }
    }

    func removeChapter(_ id: Chapter.ID) {
        guard let index = chapters.firstIndex(where: { $0.id == id }) else { return }
        recordUndo("Remove Chapter")
        captions.chapters.remove(at: index)
    }

    // MARK: Markers

    /// Adds a marker at `time` (timeline seconds), or returns the one already there.
    @discardableResult
    func addMarker(at time: Double, note: String = "") -> Marker.ID? {
        guard !isEmpty else { return nil }
        let time = min(max(time, 0), totalDuration.seconds)
        if let existing = markers.first(where: { abs($0.time - time) < 0.01 }) { return existing.id }
        recordUndo("Add Marker")
        let marker = Marker(time: time, note: note)
        markers.append(marker)
        markers.sort { $0.time < $1.time }
        return marker.id
    }

    func updateMarker(_ id: Marker.ID, undoName: String?, _ change: (inout Marker) -> Void) {
        guard let index = markers.firstIndex(where: { $0.id == id }) else { return }
        var marker = markers[index]
        change(&marker)
        marker.time = min(max(marker.time, 0), totalDuration.seconds)
        guard marker != markers[index] else { return }
        if let undoName { recordUndo(undoName) }
        markers[index] = marker
        markers.sort { $0.time < $1.time }
    }

    func removeMarker(_ id: Marker.ID) {
        guard let index = markers.firstIndex(where: { $0.id == id }) else { return }
        recordUndo("Remove Marker")
        markers.remove(at: index)
    }

    func removeAllMarkers() {
        guard !markers.isEmpty else { return }
        recordUndo("Remove All Markers")
        markers = []
    }

    /// Splits clip `id` at the music's beats inside it (every `every`th beat), as one undo step.
    /// Returns the number of cuts made.
    @discardableResult
    func splitAtBeats(_ id: Clip.ID, every: Int = 1) -> Int {
        guard let segment = segments.first(where: { $0.id == id }), !segment.clip.isFreezeFrame else { return 0 }
        let start = segment.start.seconds, end = segment.end.seconds
        let margin = max(segment.clip.frameDuration.seconds * 2, 0.1)
        let beats = musicBeats.enumerated()
            .filter { $0.offset % max(every, 1) == 0 }.map(\.element)
            .filter { $0 > start + margin && $0 < end - margin }
        guard !beats.isEmpty else { return 0 }
        let undoCount = undoStack.count
        var cuts = 0
        // From the end, so the times before each cut stay where they were.
        for beat in beats.reversed() where split(at: Timecode.time(seconds: beat)) { cuts += 1 }
        // One undo step for all the cuts.
        if cuts > 1, undoStack.count == undoCount + cuts {
            let first = undoStack[undoCount]
            undoStack.removeLast(cuts)
            undoStack.append(("Split at Beats", first.snapshot))
            changeCount -= cuts - 1
        } else if cuts == 1 {
            undoStack[undoStack.count - 1].name = "Split at Beats"
        }
        return cuts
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
            remember(url)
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
        let captions: Captions
        let markers: [Marker]
        let voiceOvers: [VoiceOver]
        let ducking: Ducking
        let binURLs: [URL]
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
        revision += 1
    }

    func redo() {
        guard let entry = redoStack.popLast() else { return }
        undoStack.append((entry.name, currentSnapshot))
        restore(entry.snapshot)
        changeCount += 1
        revision += 1
    }

    private var currentSnapshot: Snapshot {
        Snapshot(clips: clips, selectedClipID: selectedClipID, music: music, normalization: normalization, titles: titles,
                 overlays: overlays, captions: captions, markers: markers, voiceOvers: voiceOvers, ducking: ducking,
                 binURLs: binURLs)
    }

    /// Records the current state for undo, e.g. when a slider drag begins.
    func registerUndo(_ name: String) {
        recordUndo(name)
    }

    private func recordUndo(_ name: String) {
        // The saved state was undone and is now dropped from redo: it can't be reached again.
        if changeCount < savedChangeCount { savedChangeCount = Int.min }
        changeCount += 1
        revision += 1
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
        captions = snapshot.captions
        markers = snapshot.markers
        voiceOvers = snapshot.voiceOvers
        ducking = snapshot.ducking
        binURLs = snapshot.binURLs
        let existing = Set(clips.map(\.id))
        selectedClipIDs = selectedClipIDs.filter { existing.contains($0) }
        if let id = selectedClipID { selectedClipIDs.insert(id) }
        if let id = selectedVoiceOverID, !voiceOvers.contains(where: { $0.id == id }) { selectedVoiceOverID = nil }
        if let id = selectedSubtitleID, !subtitles.contains(where: { $0.id == id }) { selectedSubtitleID = nil }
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
    var captions = Captions()
    var voiceOvers: [VoiceOver] = []
    var ducking = Ducking()

    /// The files the result is made from.
    var mediaURLs: [URL] {
        clips.map(\.url) + overlays.map(\.clip.url) + voiceOvers.map(\.url) + (music.map { [$0.url] } ?? [])
    }

    /// Titles and burnt-in subtitles, as the renderer draws them.
    var renderedTitles: [TitleOverlay] { titles + captions.burntInTitles }

    var hasAudioChanges: Bool {
        music != nil || normalization.isEnabled || !voiceOvers.isEmpty
            || clips.contains { !$0.audio.isNeutral || $0.changesSpeed || $0.isReversed || $0.isFreezeFrame }
            || overlays.contains(where: \.isAudible)
            || clips.indices.contains { TimelineLayout.transitionDuration(after: $0, in: clips) > 0 }
            || clips.indices.contains { TimelineLayout.audioCutOffset(after: $0, in: clips) != 0 }
    }

    /// Whether the picture differs from the sources (processing, speed, transitions or titles),
    /// which rules out a lossless export.
    var hasVideoChanges: Bool {
        !renderedTitles.isEmpty || !overlays.isEmpty
            || clips.contains { !$0.video.isNeutral || $0.changesSpeed || $0.isReversed || $0.isFreezeFrame }
            || clips.indices.contains { TimelineLayout.transitionDuration(after: $0, in: clips) > 0 }
    }
}

/// The settings of a clip that `EditorProject.updateClip` may change.
struct ClipSettings: Equatable {
    var audio: AudioSettings
    var video: VideoSettings
    var speed: Double
    var speedRamp: SpeedRamp?
    var transition: Transition?
    /// Only for freeze frames: how long the frame is held. Setting it on another clip does nothing.
    var freezeDuration: Double?
    /// J- or L-cut to the next clip.
    var audioCutOffset: Double?

    init(_ clip: Clip) {
        audio = clip.audio
        video = clip.video
        speed = clip.speed
        speedRamp = clip.speedRamp
        transition = clip.transition
        freezeDuration = clip.freezeDuration
        audioCutOffset = clip.audioCutOffset
    }

    func apply(to clip: inout Clip) {
        clip.audio = audio
        clip.video = video
        clip.speed = speed
        clip.speedRamp = clip.isFreezeFrame ? nil : speedRamp
        clip.transition = transition
        clip.audioCutOffset = audioCutOffset == 0 ? nil : audioCutOffset
        if clip.isFreezeFrame, let freezeDuration { clip.freezeDuration = freezeDuration }
    }
}
