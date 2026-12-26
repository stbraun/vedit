import CoreMedia
import SwiftUI

/// The joined sequence: ruler (drag to scrub), a track with one strip per clip (click to select
/// and seek, drag to reorder, drag an edge to trim), and the playhead. The slider zooms.
struct TimelineView: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player
    @Environment(TrimPreview.self) private var trimPreview

    @State private var zoom: Double = 1
    @State private var visibleRect: CGRect = .zero
    @State private var scrollPosition = ScrollPosition(edge: .leading)
    @State private var drag: ClipDrag?
    @State private var trim: TrimDrag?
    @State private var laneDrag: LaneDrag?

    /// A block in the titles or overlays row.
    private enum LaneItem: Equatable {
        case title(TitleOverlay.ID)
        case overlay(Overlay.ID)
    }

    /// A title or overlay block being moved or resized; undo is recorded with the first change.
    private struct LaneDrag {
        enum Mode { case move, start, end }
        let item: LaneItem
        let mode: Mode
        let originalStart: Double
        let originalDuration: Double
        /// For overlays: where the used part of the source started.
        let originalSourceStart: Double
        var recordedUndo = false
    }

    private struct ClipDrag {
        let clipID: Clip.ID
        var translation: CGFloat = 0
        var isMoving = false
        var targetIndex: Int
    }

    /// A trim handle being dragged. The project is only changed when the drag ends.
    private struct TrimDrag {
        let clipID: Clip.ID
        let edge: EditorProject.TrimEdge
        let original: CMTimeRange
        var proposed: CMTimeRange
    }

    private let rulerHeight: CGFloat = 22
    private let stripHeight: CGFloat = 64
    private let waveformHeight: CGFloat = 30
    private let musicHeight: CGFloat = 32
    private let titleRowHeight: CGFloat = 22
    private let overlayRowHeight: CGFloat = 22
    private var showsOverlayRow: Bool { !project.overlays.isEmpty }
    private var trackHeight: CGFloat { stripHeight + waveformHeight }
    private var showsTitleRow: Bool { !project.titles.isEmpty }
    private var contentHeight: CGFloat {
        rulerHeight + (showsTitleRow ? titleRowHeight + 4 : 0) + (showsOverlayRow ? overlayRowHeight + 4 : 0) + trackHeight
            + (project.music == nil ? 0 : musicHeight + 4)
    }
    private let horizontalInset: CGFloat = 12
    private let dragThreshold: CGFloat = 4

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            GeometryReader { geometry in
                timeline(viewportWidth: geometry.size.width)
            }
            .frame(height: contentHeight + 12)
        }
        .background(.background.secondary)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text(sequenceSummary)
            if let clip = project.selectedClip {
                Divider().frame(height: 14)
                Label(clip.name, systemImage: "film")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(clipDetails(clip))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button { project.requestImport(.append) } label: {
                Label("Add Clips…", systemImage: "plus")
            }
            .controlSize(.small)
            .help("Append videos to the end of the timeline (⌘I)")
            Divider().frame(height: 14)
            Image(systemName: "minus.magnifyingglass")
                .foregroundStyle(.secondary)
            Slider(value: $zoom, in: 1...40)
                .frame(width: 120)
                .controlSize(.small)
                .help("Zoom timeline")
            Image(systemName: "plus.magnifyingglass")
                .foregroundStyle(.secondary)
            Button("Fit") { zoom = 1 }
                .controlSize(.small)
                .disabled(zoom == 1)
        }
        .font(.callout)
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, 6)
    }

    private var sequenceSummary: String {
        let count = project.clips.count
        let total = Timecode.string(for: project.totalDuration, fps: player.frameRate)
        var summary = "\(count) clip\(count == 1 ? "" : "s") · \(total)"
        if let range = project.markedRange {
            summary += " · marked \(Timecode.string(for: range.duration, fps: player.frameRate))"
        }
        return summary
    }

    private func clipDetails(_ clip: Clip) -> String {
        if clip.isStill {
            return "image · \(Int(clip.naturalSize.width))×\(Int(clip.naturalSize.height))"
                + " · shown for \(Timecode.string(for: clip.usedDuration, fps: clip.frameRate))"
        }
        var details = "\(Int(clip.naturalSize.width))×\(Int(clip.naturalSize.height))"
            + " · \(OutputFormat.frameRateLabel(clip.frameRate)) fps"
            + (clip.hasAudio ? " · audio" : "")
        if clip.isTrimmed {
            let range = clip.sourceRange
            details += " · uses \(Timecode.string(for: range.start, fps: clip.frameRate))"
                + "–\(Timecode.string(for: range.end, fps: clip.frameRate))"
                + " of \(Timecode.string(for: clip.duration, fps: clip.frameRate))"
        }
        return details
    }

    // MARK: Timeline

    private func timeline(viewportWidth: CGFloat) -> some View {
        let duration = max(project.totalDuration.seconds, 0.001)
        let fitWidth = max(viewportWidth - 2 * horizontalInset, 1)
        let contentWidth = (fitWidth * zoom).rounded()
        let pixelsPerSecond = contentWidth / duration
        let playheadX = player.currentTime.seconds * pixelsPerSecond

        return ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    TimeRulerView(duration: duration, pixelsPerSecond: pixelsPerSecond)
                        .frame(width: contentWidth, height: rulerHeight)
                        .contentShape(Rectangle())
                        .gesture(scrubGesture(pixelsPerSecond: pixelsPerSecond))
                    if showsTitleRow {
                        titleRow(pixelsPerSecond: pixelsPerSecond)
                            .frame(width: contentWidth, height: titleRowHeight, alignment: .topLeading)
                            .padding(.bottom, 4)
                    }
                    if showsOverlayRow {
                        overlayRow(pixelsPerSecond: pixelsPerSecond)
                            .frame(width: contentWidth, height: overlayRowHeight, alignment: .topLeading)
                            .padding(.bottom, 4)
                    }
                    clipTrack(pixelsPerSecond: pixelsPerSecond)
                        .frame(width: contentWidth, height: trackHeight, alignment: .topLeading)
                    if let music = project.music {
                        musicRow(music, pixelsPerSecond: pixelsPerSecond)
                            .frame(width: contentWidth, height: musicHeight, alignment: .leading)
                            .padding(.top, 4)
                    }
                }
                if let range = project.markedRange {
                    markedBand(range, pixelsPerSecond: pixelsPerSecond)
                }
                playhead
                    .offset(x: playheadX - 6)
            }
            .frame(width: contentWidth, alignment: .leading)
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, 6)
        }
        .scrollIndicators(zoom > 1 ? .visible : .hidden)
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in
            visibleRect = rect
        }
        .onChange(of: player.currentTime) {
            followPlayhead(x: playheadX + horizontalInset)
        }
    }

    private func clipTrack(pixelsPerSecond: Double) -> some View {
        let segments = project.segments
        let positions = layoutPositions(segments, pixelsPerSecond: pixelsPerSecond)

        return ZStack(alignment: .topLeading) {
            ForEach(segments) { segment in
                let isDragged = drag?.clipID == segment.id && drag?.isMoving == true
                let activeTrim = trim?.clipID == segment.id ? trim : nil
                ClipStripView(
                    clip: segment.clip,
                    range: activeTrim?.proposed ?? segment.clip.sourceRange,
                    pixelsPerSecond: pixelsPerSecond,
                    height: stripHeight,
                    waveformHeight: waveformHeight,
                    audio: audioState(for: segment.clip),
                    isSelected: segment.id == project.selectedClipID,
                    isTrimming: activeTrim != nil,
                    onTrimChanged: { edge, dx in
                        updateTrim(segment, edge: edge, translation: dx, pixelsPerSecond: pixelsPerSecond)
                    },
                    onTrimEnded: { _ in endTrim() }
                )
                .offset(x: (positions[segment.id] ?? 0) + trimOffset(activeTrim, pixelsPerSecond: pixelsPerSecond))
                .zIndex(isDragged || activeTrim != nil ? 1 : 0)
                .opacity(isDragged ? 0.8 : 1)
                .shadow(radius: isDragged ? 6 : 0)
                .contextMenu { clipMenu(segment.clip) }
            }
            ForEach(segments.filter { $0.overlapOut > .zero }) { segment in
                transitionMarker(after: segment, pixelsPerSecond: pixelsPerSecond)
                    .offset(x: (segment.end - segment.overlapOut).seconds * pixelsPerSecond)
                    .opacity(drag?.isMoving == true || trim != nil ? 0 : 1)
                    .zIndex(2)
            }
        }
        .animation(.easeOut(duration: 0.15), value: drag?.targetIndex)
        .contentShape(Rectangle())
        .gesture(clipGesture(segments: segments, pixelsPerSecond: pixelsPerSecond))
    }

    /// X position of every clip. While a clip is dragged, the others make room at the drop position
    /// and the dragged clip follows the pointer.
    private func layoutPositions(_ segments: [EditorProject.Segment], pixelsPerSecond: Double) -> [Clip.ID: CGFloat] {
        var positions: [Clip.ID: CGFloat] = [:]
        guard let drag, drag.isMoving, let dragged = segments.first(where: { $0.id == drag.clipID }) else {
            for segment in segments { positions[segment.id] = segment.start.seconds * pixelsPerSecond }
            return positions
        }
        var order = segments.filter { $0.id != drag.clipID }
        order.insert(dragged, at: min(drag.targetIndex, order.count))
        var x: CGFloat = 0
        for segment in order {
            positions[segment.id] = x
            x += segment.duration.seconds * pixelsPerSecond
        }
        positions[dragged.id] = dragged.start.seconds * pixelsPerSecond + drag.translation
        return positions
    }

    @ViewBuilder
    private func clipMenu(_ clip: Clip) -> some View {
        Button("Reset Trim") { project.resetTrim(clip.id) }
            .disabled(!clip.isTrimmed)
        Button("Split at Playhead") { project.split(at: player.currentTime) }
            .disabled(project.segment(at: player.currentTime)?.id != clip.id)
        Button("Duplicate") { project.duplicate(clip.id) }
        Divider()
        Menu("Transition to Next Clip") {
            Button("None") { project.updateClip(clip.id, undoName: "Remove Transition") { $0.transition = nil } }
            ForEach(Transition.Kind.allCases) { kind in
                Button(kind.title) {
                    project.updateClip(clip.id, undoName: "Set Transition") { settings in
                        var transition = settings.transition ?? Transition()
                        transition.kind = kind
                        settings.transition = transition
                    }
                }
            }
        }
        .disabled(project.clips.last?.id == clip.id)
        Menu("Speed") {
            ForEach(Speed.presets, id: \.self) { speed in
                Button(Speed.label(speed)) {
                    project.updateClip(clip.id, undoName: "Change Speed") { $0.speed = speed }
                }
            }
        }
        Button("Video Settings…") {
            project.selectedClipID = clip.id
            project.inspectorTab = .video
        }
        Divider()
        Button("Move Left") { project.move(clip.id, by: -1) }
            .disabled(!project.canMove(clip.id, by: -1))
        Button("Move Right") { project.move(clip.id, by: 1) }
            .disabled(!project.canMove(clip.id, by: 1))
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([clip.url]) }
        Divider()
        Button("Remove from Timeline", role: .destructive) { project.remove(clip.id) }
    }

    /// The In–Out range: a tinted band with a bar along the ruler.
    private func markedBand(_ range: CMTimeRange, pixelsPerSecond: Double) -> some View {
        let width = max(range.duration.seconds * pixelsPerSecond, 1)
        return ZStack(alignment: .top) {
            Rectangle().fill(Color.accentColor.opacity(0.15))
            Rectangle().fill(Color.accentColor).frame(height: 4)
        }
        .frame(width: width, height: contentHeight)
        .overlay(alignment: .leading) {
            if project.markIn != nil { Rectangle().fill(Color.accentColor).frame(width: 2) }
        }
        .overlay(alignment: .trailing) {
            if project.markOut != nil { Rectangle().fill(Color.accentColor).frame(width: 2) }
        }
        .offset(x: range.start.seconds * pixelsPerSecond)
        .allowsHitTesting(false)
        .help("Marked range")
    }

    private var playhead: some View {
        VStack(spacing: 0) {
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: 10))
                .frame(width: 12, height: 10)
            Rectangle()
                .frame(width: 2)
        }
        .foregroundStyle(.red)
        .frame(width: 12, height: contentHeight)
        .allowsHitTesting(false)
    }

    // MARK: Transitions

    /// A badge over the overlap of two clips; click to edit the transition in the inspector.
    private func transitionMarker(after segment: EditorProject.Segment, pixelsPerSecond: Double) -> some View {
        let width = max(segment.overlapOut.seconds * pixelsPerSecond, 8)
        let kind = segment.clip.transition?.kind ?? .crossDissolve
        return ZStack {
            LinearGradient(colors: [.clear, .white.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
            Image(systemName: kind == .dipToBlack ? "circle.lefthalf.filled" : "square.on.square")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .padding(3)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
        }
        .frame(width: width, height: stripHeight)
        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.yellow.opacity(0.8), lineWidth: 1) }
        .contentShape(Rectangle())
        .onTapGesture {
            project.selectedClipID = segment.id
            project.selectedTitleID = nil
            project.inspectorTab = .video
        }
        .help("\(kind.title), \(String(format: "%.2f", segment.overlapOut.seconds)) s — click to edit")
    }

    // MARK: Titles and overlays

    /// Text titles above the clips: click to select, drag to move, drag an edge to change the length.
    private func titleRow(pixelsPerSecond: Double) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(project.titles) { title in
                laneBlock(.title(title.id), label: title.text.isEmpty ? "Title" : title.text, systemImage: "textformat",
                          tint: .teal, start: title.start, duration: title.duration,
                          isSelected: title.id == project.selectedTitleID, pixelsPerSecond: pixelsPerSecond)
                    .contextMenu {
                        Button("Edit Title") { select(.title(title.id)) }
                        Button("Remove Title", role: .destructive) { project.removeTitle(title.id) }
                    }
                    .help(title.text)
            }
        }
    }

    /// Overlays (logos, picture-in-picture) between the titles and the clips; same gestures.
    private func overlayRow(pixelsPerSecond: Double) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(project.overlays) { overlay in
                laneBlock(.overlay(overlay.id), label: overlay.name, systemImage: overlay.clip.isStill ? "photo" : "pip",
                          tint: .orange, start: overlay.start, duration: overlay.duration,
                          isSelected: overlay.id == project.selectedOverlayID, pixelsPerSecond: pixelsPerSecond)
                    .contextMenu {
                        Button("Edit Overlay") { select(.overlay(overlay.id)) }
                        Button("Bring Forward") { project.restack(overlay.id, by: 1) }
                            .disabled(project.overlays.last?.id == overlay.id)
                        Button("Send Backward") { project.restack(overlay.id, by: -1) }
                            .disabled(project.overlays.first?.id == overlay.id)
                        Divider()
                        Button("Remove Overlay", role: .destructive) { project.removeOverlay(overlay.id) }
                    }
                    .help("Overlay: \(overlay.name)")
            }
        }
    }

    private func laneBlock(_ item: LaneItem, label: String, systemImage: String, tint: Color, start: Double,
                           duration: Double, isSelected: Bool, pixelsPerSecond: Double) -> some View {
        let width = max(duration * pixelsPerSecond, 6)
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4)
                .fill(tint.opacity(isSelected ? 0.75 : 0.45))
            Label(label, systemImage: systemImage)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
        }
        .frame(width: width, height: titleRowHeight)
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(isSelected ? Color.white : tint, lineWidth: isSelected ? 2 : 1)
        }
        .contentShape(Rectangle())
        .gesture(laneGesture(item, mode: .move, pixelsPerSecond: pixelsPerSecond))
        .overlay(alignment: .leading) { laneHandle(item, mode: .start, pixelsPerSecond: pixelsPerSecond) }
        .overlay(alignment: .trailing) { laneHandle(item, mode: .end, pixelsPerSecond: pixelsPerSecond) }
        .offset(x: start * pixelsPerSecond)
    }

    private func laneHandle(_ item: LaneItem, mode: LaneDrag.Mode, pixelsPerSecond: Double) -> some View {
        Color.clear
            .frame(width: 6)
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: mode == .start ? .leading : .trailing))
            .gesture(laneGesture(item, mode: mode, pixelsPerSecond: pixelsPerSecond))
    }

    private func select(_ item: LaneItem) {
        switch item {
        case .title(let id):
            project.selectedTitleID = id
            project.inspectorTab = .text
        case .overlay(let id):
            project.selectedOverlayID = id
            project.inspectorTab = .overlays
        }
    }

    /// Start, duration and (for overlays) source start of a lane item as it is now.
    private func timing(of item: LaneItem) -> (start: Double, duration: Double, sourceStart: Double)? {
        switch item {
        case .title(let id):
            project.titles.first { $0.id == id }.map { ($0.start, $0.duration, 0) }
        case .overlay(let id):
            project.overlays.first { $0.id == id }.map { ($0.start, $0.duration, $0.clip.sourceRange.start.seconds) }
        }
    }

    private func laneGesture(_ item: LaneItem, mode: LaneDrag.Mode, pixelsPerSecond: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if laneDrag == nil {
                    guard let timing = timing(of: item) else { return }
                    select(item)
                    laneDrag = LaneDrag(item: item, mode: mode, originalStart: timing.start,
                                        originalDuration: timing.duration, originalSourceStart: timing.sourceStart)
                }
                guard var current = laneDrag, abs(value.translation.width) >= 1 else { return }
                if player.isPlaying { player.pause() }
                let delta = value.translation.width / pixelsPerSecond
                let undoName: String? = current.recordedUndo
                    ? nil : (current.mode == .move ? "Move" : "Change Length")
                let before = timing(of: item)
                applyLaneDrag(current, delta: delta, undoName: undoName)
                // A change clamped away records nothing, so the next one must still record the undo.
                if let after = timing(of: item), before.map({ $0 != after }) ?? false {
                    current.recordedUndo = true
                    laneDrag = current
                }
            }
            .onEnded { value in
                defer { laneDrag = nil }
                guard let current = laneDrag, current.mode == .move, abs(value.translation.width) < 1,
                      let timing = timing(of: current.item) else { return }
                player.seek(toSeconds: timing.start)
            }
    }

    private func applyLaneDrag(_ drag: LaneDrag, delta: Double, undoName: String?) {
        let start = drag.originalStart, duration = drag.originalDuration, end = start + duration
        switch drag.item {
        case .title(let id):
            let minimum = TitleOverlay.minDuration
            project.updateTitle(id, undoName: undoName) { title in
                switch drag.mode {
                case .move:
                    title.start = start + delta
                case .start:
                    title.start = min(max(start + delta, 0), end - minimum)
                    title.duration = end - title.start
                case .end:
                    title.duration = duration + delta
                }
            }
        case .overlay(let id):
            let minimum = Overlay.minDuration
            project.updateOverlay(id, undoName: undoName) { overlay in
                switch drag.mode {
                case .move:
                    overlay.start = start + delta
                case .start:
                    // The end stays put; the source is trimmed (or extended) by the same amount.
                    let shift = min(max(delta, -start, -drag.originalSourceStart), duration - minimum)
                    overlay.start = start + shift
                    overlay.clip.sourceRange = CMTimeRange(
                        start: Timecode.time(seconds: drag.originalSourceStart + shift),
                        duration: Timecode.time(seconds: duration - shift))
                case .end:
                    overlay.clip.sourceRange.duration = Timecode.time(seconds: duration + delta)
                }
            }
        }
    }

    // MARK: Audio

    private func audioState(for clip: Clip) -> ClipStripView.AudioState {
        guard clip.hasAudio else { return .none }
        switch project.analyses.state(for: clip.url) {
        case .ready(let analysis):
            let normalization = project.normalizationGainDB(for: clip)
            return .ready(analysis, gainDB: AudioLevels.totalGainDB(clip.audio, normalizationDB: normalization))
        case .unavailable: return .none
        case .analyzing, nil: return .analyzing
        }
    }

    /// The music track under the clips: from 0:00 to where the music (or the video) ends.
    private func musicRow(_ music: MusicTrack, pixelsPerSecond: Double) -> some View {
        let total = project.totalDuration.seconds
        let musicDuration = music.duration.seconds
        let coverage = music.loops ? total : min(musicDuration, total)
        let width = max(coverage * pixelsPerSecond, 2)
        let gain = Double(AudioLevels.linear(AudioLevels.totalGainDB(
            music.audio, normalizationDB: project.normalizationGainDB(for: music))))
        let settings = music.audio

        return ZStack(alignment: .leading) {
            Color.purple.opacity(0.25)
            WaveformView(
                analysis: project.analyses.analysis(for: music.url), pixelsPerSecond: pixelsPerSecond,
                sourceTime: { music.loops ? $0.truncatingRemainder(dividingBy: musicDuration) : $0 },
                level: { gain * AudioLevels.fadeEnvelope(at: $0, duration: coverage, settings: settings) },
                color: .purple)
            Label(music.name + (music.loops ? " (loop)" : ""), systemImage: "music.note")
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .shadow(radius: 2)
        }
        .frame(width: width, height: musicHeight)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.purple.opacity(0.7), lineWidth: 1) }
        .contextMenu {
            Toggle("Loop Music", isOn: Binding(
                get: { music.loops },
                set: { loops in project.updateMusic(undoName: "Loop Music") { $0.loops = loops } }))
            Button("Replace Music…") { project.requestImport(.music) }
            Divider()
            Button("Remove Music", role: .destructive) { project.removeMusic() }
        }
        .help("Background music: \(music.name)")
    }

    // MARK: Trimming

    /// While the start is dragged, the clip's left edge follows the pointer (its end stays put);
    /// the timeline closes up when the drag ends.
    private func trimOffset(_ trim: TrimDrag?, pixelsPerSecond: Double) -> CGFloat {
        guard let trim, trim.edge == .start,
              let speed = project.clips.first(where: { $0.id == trim.clipID })?.speed else { return 0 }
        return (trim.proposed.start - trim.original.start).seconds / speed * pixelsPerSecond
    }

    private func updateTrim(_ segment: EditorProject.Segment, edge: EditorProject.TrimEdge,
                            translation: CGFloat, pixelsPerSecond: Double) {
        let clip = segment.clip
        if trim?.clipID != segment.id || trim?.edge != edge {
            if player.isPlaying { player.pause() }
            trim = TrimDrag(clipID: clip.id, edge: edge, original: clip.sourceRange, proposed: clip.sourceRange)
        }
        guard var current = trim else { return }
        // The pointer moves in timeline time; trims are in source time.
        let delta = Timecode.time(seconds: translation / pixelsPerSecond * clip.speed)
        switch edge {
        case .start:
            current.proposed = clip.range(current.original, withStart: current.original.start + delta)
            trimPreview.show(clip, at: current.proposed.start,
                             caption: "Start \(Timecode.string(for: current.proposed.start, fps: clip.frameRate))"
                                + " · \(durationLabel(current.proposed.duration, clip))")
        case .end:
            current.proposed = clip.range(current.original, withEnd: current.original.end + delta)
            trimPreview.show(clip, at: current.proposed.end - clip.frameDuration,
                             caption: "End \(Timecode.string(for: current.proposed.end, fps: clip.frameRate))"
                                + " · \(durationLabel(current.proposed.duration, clip))")
        }
        trim = current
    }

    private func endTrim() {
        defer {
            trim = nil
            trimPreview.hide()
        }
        guard let trim else { return }
        project.trim(trim.clipID, to: trim.proposed, showing: trim.edge)
    }

    private func durationLabel(_ duration: CMTime, _ clip: Clip) -> String {
        "duration \(Timecode.string(for: duration, fps: clip.frameRate))"
    }

    // MARK: Gestures

    private func scrubGesture(pixelsPerSecond: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if player.isPlaying { player.pause() }
                player.seek(toSeconds: value.location.x / pixelsPerSecond)
            }
    }

    /// Click: select the clip and move the playhead there. Drag: reorder the clip.
    private func clipGesture(segments: [EditorProject.Segment], pixelsPerSecond: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if drag == nil {
                    let time = Timecode.time(seconds: value.startLocation.x / pixelsPerSecond)
                    guard let segment = project.segment(at: time),
                          let index = segments.firstIndex(where: { $0.id == segment.id }) else { return }
                    drag = ClipDrag(clipID: segment.id, targetIndex: index)
                }
                guard var current = drag else { return }
                if !current.isMoving, abs(value.translation.width) < dragThreshold { return }
                current.isMoving = true
                current.translation = value.translation.width
                current.targetIndex = dropIndex(for: current, segments: segments, pixelsPerSecond: pixelsPerSecond)
                drag = current
            }
            .onEnded { value in
                defer { drag = nil }
                guard let current = drag else { return }
                if current.isMoving {
                    project.move(current.clipID, to: current.targetIndex)
                } else {
                    project.selectedClipID = current.clipID
                    project.selectedTitleID = nil
                    project.selectedOverlayID = nil
                    player.seek(toSeconds: value.location.x / pixelsPerSecond)
                }
            }
    }

    /// Where the dragged clip would land: the number of other clips whose center lies left of its center.
    private func dropIndex(for drag: ClipDrag, segments: [EditorProject.Segment], pixelsPerSecond: Double) -> Int {
        guard let dragged = segments.first(where: { $0.id == drag.clipID }) else { return drag.targetIndex }
        let center = (dragged.start.seconds + dragged.duration.seconds / 2) * pixelsPerSecond + drag.translation
        var x: CGFloat = 0
        var index = 0
        for segment in segments where segment.id != drag.clipID {
            let width = segment.duration.seconds * pixelsPerSecond
            if x + width / 2 < center { index += 1 }
            x += width
        }
        return index
    }

    /// Keeps the playhead in view while playing when the timeline is zoomed in.
    private func followPlayhead(x: Double) {
        guard zoom > 1, player.isPlaying, visibleRect.width > 0 else { return }
        if x > visibleRect.maxX - 24 || x < visibleRect.minX {
            scrollPosition.scrollTo(x: max(x - 24, 0))
        }
    }
}
