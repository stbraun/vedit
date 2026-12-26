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
    @State private var titleDrag: TitleDrag?

    /// A title block being moved or resized; undo is recorded once when the drag starts.
    private struct TitleDrag {
        enum Mode { case move, start, end }
        let titleID: TitleOverlay.ID
        let mode: Mode
        let original: TitleOverlay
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
    private var trackHeight: CGFloat { stripHeight + waveformHeight }
    private var showsTitleRow: Bool { !project.titles.isEmpty }
    private var contentHeight: CGFloat {
        rulerHeight + (showsTitleRow ? titleRowHeight + 4 : 0) + trackHeight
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
        return "\(count) clip\(count == 1 ? "" : "s") · \(total)"
    }

    private func clipDetails(_ clip: Clip) -> String {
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
                    clipTrack(pixelsPerSecond: pixelsPerSecond)
                        .frame(width: contentWidth, height: trackHeight, alignment: .topLeading)
                    if let music = project.music {
                        musicRow(music, pixelsPerSecond: pixelsPerSecond)
                            .frame(width: contentWidth, height: musicHeight, alignment: .leading)
                            .padding(.top, 4)
                    }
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

    // MARK: Titles

    /// Text titles above the clips: click to select, drag to move, drag an edge to change the length.
    private func titleRow(pixelsPerSecond: Double) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(project.titles) { title in
                titleBlock(title, pixelsPerSecond: pixelsPerSecond)
                    .offset(x: title.start * pixelsPerSecond)
            }
        }
    }

    private func titleBlock(_ title: TitleOverlay, pixelsPerSecond: Double) -> some View {
        let isSelected = title.id == project.selectedTitleID
        let width = max(title.duration * pixelsPerSecond, 6)
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.teal.opacity(isSelected ? 0.75 : 0.45))
            Label(title.text.isEmpty ? "Title" : title.text, systemImage: "textformat")
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
        }
        .frame(width: width, height: titleRowHeight)
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(isSelected ? Color.white : Color.teal, lineWidth: isSelected ? 2 : 1)
        }
        .contentShape(Rectangle())
        .gesture(titleGesture(title, mode: .move, pixelsPerSecond: pixelsPerSecond))
        .overlay(alignment: .leading) { titleHandle(title, mode: .start, pixelsPerSecond: pixelsPerSecond) }
        .overlay(alignment: .trailing) { titleHandle(title, mode: .end, pixelsPerSecond: pixelsPerSecond) }
        .contextMenu {
            Button("Edit Title") { selectTitle(title) }
            Button("Remove Title", role: .destructive) { project.removeTitle(title.id) }
        }
        .help(title.text)
    }

    private func titleHandle(_ title: TitleOverlay, mode: TitleDrag.Mode, pixelsPerSecond: Double) -> some View {
        Color.clear
            .frame(width: 6)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(titleGesture(title, mode: mode, pixelsPerSecond: pixelsPerSecond))
    }

    private func selectTitle(_ title: TitleOverlay) {
        project.selectedTitleID = title.id
        project.inspectorTab = .text
    }

    private func titleGesture(_ title: TitleOverlay, mode: TitleDrag.Mode, pixelsPerSecond: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if titleDrag == nil {
                    selectTitle(title)
                    titleDrag = TitleDrag(titleID: title.id, mode: mode, original: title)
                }
                guard var current = titleDrag, abs(value.translation.width) >= 1 else { return }
                if player.isPlaying { player.pause() }
                let original = current.original
                let delta = value.translation.width / pixelsPerSecond
                // Undo is recorded once, by the first change of this drag.
                let undoName: String? = current.recordedUndo
                    ? nil : (current.mode == .move ? "Move Title" : "Change Title Length")
                let mode = current.mode
                let before = project.titles
                project.updateTitle(original.id, undoName: undoName) { title in
                    switch mode {
                    case .move:
                        title.start = original.start + delta
                    case .start:
                        let end = original.start + original.duration
                        title.start = min(max(original.start + delta, 0), end - TitleOverlay.minDuration)
                        title.duration = end - title.start
                    case .end:
                        title.duration = original.duration + delta
                    }
                }
                // A change clamped away records nothing, so the next one must still record the undo.
                if project.titles != before {
                    current.recordedUndo = true
                    titleDrag = current
                }
            }
            .onEnded { value in
                defer { titleDrag = nil }
                guard let current = titleDrag, current.mode == .move, abs(value.translation.width) < 1,
                      let title = project.titles.first(where: { $0.id == current.titleID }) else { return }
                player.seek(toSeconds: title.start)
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
