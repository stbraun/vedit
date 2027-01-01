import AppKit
import SwiftUI

/// Picture settings of the selected clips: speed, transition, transform, colour, look and fades.
/// The values shown are those of `selectedClip`; changes go to every selected clip, except for what
/// belongs to one clip's media (keyframes, stabilization, blur regions, playing backwards).
struct VideoInspector: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player

    /// The clips that changes apply to. Controls capture it when they are drawn, so that a number
    /// being typed still goes to the clips it was meant for when the selection changes.
    private var ids: Set<Clip.ID> { project.selectedClipIDs }

    var body: some View {
        let ids = ids
        Form {
            if let clip = project.selectedClip {
                timingSection(clip)
                motionSection(clip)
                transformSection(clip)
                colorSection(clip)
                PictureKeyframesSection(clip: clip)
                GradingSection(clip: clip, ids: ids)
                lookSection(clip)
                PictureFinishSection(video: clip.video, onBegin: { project.registerUndo($0) },
                                     onChange: { name, change in project.updateClips(ids, undoName: name) { change(&$0.video) } })
                fadeSection(clip)
                StabilizationSection(video: clip.video, isMovie: !clip.showsSinglePicture,
                                     covers: EditorProject.stabilizationCovers(clip),
                                     onAnalyze: { Task { await project.stabilize(clip.id) } },
                                     onBegin: { project.registerUndo($0) },
                                     onChange: { name, change in project.updateVideo(of: clip.id, undoName: name, change) })
                PrivacyBlurSection(video: clip.video, onBegin: { project.registerUndo($0) },
                                   onChange: { name, change in project.updateVideo(of: clip.id, undoName: name, change) },
                                   onTrack: clip.showsSinglePicture ? nil : { region in
                                       Task { await project.trackBlurRegion(region, inClip: clip.id, at: player.currentTime) }
                                   })
                Section {
                    Button("Reset All Picture Settings") {
                        project.updateClips(ids, undoName: "Reset Picture") {
                            $0.video = VideoSettings()
                            $0.speed = 1
                            $0.speedRamp = nil
                            $0.transition = nil
                        }
                    }
                    .disabled(project.selectedClips.allSatisfy {
                        $0.video.isNeutral && !$0.changesSpeed && $0.transition == nil
                    })
                }
            } else {
                Text("Select a clip in the timeline to adjust its picture.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Sections

    private func timingSection(_ clip: Clip) -> some View {
        Section("Speed & Transition – \(clip.name)") {
            if let freeze = clip.freezeDuration {
                slider("Freeze length", freeze, Clip.freezeRange.lowerBound...20, { String(format: "%.1f s", $0) },
                       reset: 2, clip) { $0.freezeDuration = $1 }
            } else {
                SpeedControls(clip: clip, ids: ids)
                if !clip.isStill {
                    Toggle("Play backwards", isOn: Binding(
                        get: { clip.isReversed },
                        set: { reversed in Task { await project.setReversed(clip.id, reversed) } }))
                        .disabled(project.activity != nil)
                    if clip.isReversed, clip.hasAudio {
                        Text("A clip playing backwards has no sound.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            let photos = project.selectedClips.filter(\.isPhoto)
            if let shown = photos.first(where: { $0.id == clip.id }) ?? photos.first {
                PhotoLengthControl(photos: photos, length: shown.timelineDuration.seconds)
            }
            LabeledContent("Length on timeline") {
                Text(Timecode.string(for: clip.timelineDuration, fps: project.outputFormat.frameRate)).monospacedDigit()
            }
            transitionControls(clip)
        }
    }

    /// The transition of every selected clip that has a next clip. The values are those of the
    /// inspector's clip, or of the first one that can have a transition when that is the last clip.
    @ViewBuilder
    private func transitionControls(_ clip: Clip) -> some View {
        let targets = project.clipsWithNext(in: ids)
        let targetIDs = Set(targets.map(\.id))
        let shown = targets.first { $0.id == clip.id } ?? targets.first
        let kinds = Set(targets.map { $0.transition?.kind })
        Picker("Transition to next", selection: Binding<TransitionChoice>(
            get: { kinds.count > 1 ? .mixed : .kind(shown?.transition?.kind) },
            set: { choice in
                if case .kind(let kind) = choice { project.setTransition(kind, for: targetIDs) }
            })) {
            if kinds.count > 1 { Text("Mixed").tag(TransitionChoice.mixed) }
            Text("None (cut)").tag(TransitionChoice.kind(nil))
            ForEach(Transition.Kind.allCases) { Text($0.title).tag(TransitionChoice.kind($0)) }
        }
        .disabled(targets.isEmpty)
        if let transition = (shown?.transition ?? targets.lazy.compactMap(\.transition).first) {
            InspectorSlider(title: "Duration", value: transition.duration, range: Transition.durationRange,
                            format: { String(format: "%.1f s", $0) }, reset: 1,
                            onBegin: { project.registerUndo($0) },
                            onChange: { name, new in
                                project.updateClips(targetIDs, undoName: name) { $0.transition?.duration = new }
                            })
            if targets.count > 1 {
                if project.clips.indices.contains(where: { isTransitionLimited(after: $0, in: targetIDs) }) {
                    Text("Some transitions are limited to half of the shorter clip.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if let index = project.clips.firstIndex(where: { $0.id == shown?.id }),
                      isTransitionLimited(after: index, in: targetIDs) {
                Text(String(format: "Limited to %.1f s (half of the shorter clip).",
                            TimelineLayout.transitionDuration(after: index, in: project.clips)))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if targets.isEmpty {
            Text("The last clip has no next clip to transition to.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private enum TransitionChoice: Hashable {
        case mixed
        case kind(Transition.Kind?)
    }

    private func isTransitionLimited(after index: Int, in ids: Set<Clip.ID>) -> Bool {
        let clip = project.clips[index]
        guard ids.contains(clip.id), let transition = clip.transition else { return false }
        return TimelineLayout.transitionDuration(after: index, in: project.clips) < transition.duration - 0.01
    }

    /// Ken Burns: pan and zoom from a start framing to an end framing.
    @ViewBuilder
    private func motionSection(_ clip: Clip) -> some View {
        Section("Pan & Zoom (Ken Burns)") {
            if clip.video.animation != nil {
                Text("Keyframes set the zoom and position of this clip (see Keyframes).")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
            let ids = ids
            let movable = project.selectedClips.filter { $0.video.animation == nil }
            let moving = movable.count { $0.video.motion != nil }
            // Off while only some clips move: one click then turns it on for all.
            Toggle("Pan and zoom", isOn: Binding(
                get: { moving == movable.count },
                set: { project.setPanAndZoom($0, for: ids) }))
            if moving > 0, moving < movable.count {
                Text("On for \(moving) of \(movable.count) selected clips. Turn it on to change all of them.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let motion = clip.video.motion {
                LabeledContent("Presets") {
                    Menu("Choose") {
                        ForEach(Motion.Preset.allCases) { preset in
                            Button(preset.title) {
                                update(clip, preset.title) { if $0.animation == nil { $0.motion = Motion(preset) } }
                            }
                        }
                    }
                    .fixedSize()
                }
                framingSliders("Start", motion.start, clip, \.start)
                framingSliders("End", motion.end, clip, \.end)
                Toggle("Ease in and out", isOn: Binding(
                    get: { motion.isSmooth },
                    set: { smooth in update(clip, "Ease") { $0.motion?.isSmooth = smooth } }))
                Button("Swap Start and End") {
                    update(clip, "Swap Start and End") { video in
                        guard let motion = video.motion else { return }
                        video.motion = Motion(start: motion.end, end: motion.start, isSmooth: motion.isSmooth)
                    }
                }
            } else {
                Text("Moves slowly across the picture, zooming in or out: brings life to photos.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            }
        }
    }

    @ViewBuilder
    private func framingSliders(_ name: String, _ framing: Motion.Framing, _ clip: Clip,
                                _ end: WritableKeyPath<Motion, Motion.Framing>) -> some View {
        let percent = { (value: Double) in String(format: "%.0f %%", value * 100) }
        let shown = framing.clamped
        // Changes one value of each clip's own framing.
        let set = { (settings: inout ClipSettings, part: WritableKeyPath<Motion.Framing, Double>, value: Double) in
            guard var motion = settings.video.motion else { return }
            var new = motion[keyPath: end].clamped
            new[keyPath: part] = value
            motion[keyPath: end] = new.clamped
            settings.video.motion = motion
        }
        slider("\(name) zoom", shown.zoom, Motion.zoomRange, percent, reset: 1, clip) { set(&$0, \.zoom, $1) }
        slider("\(name) horizontal", shown.centerX, 0...1, percent, reset: 0.5, clip) { set(&$0, \.centerX, $1) }
            .disabled(shown.zoom <= 1.001)
        slider("\(name) vertical", shown.centerY, 0...1, percent, reset: 0.5, clip) { set(&$0, \.centerY, $1) }
            .disabled(shown.zoom <= 1.001)
    }

    private func transformSection(_ clip: Clip) -> some View {
        Section("Crop & Orientation") {
            LabeledContent("Rotate") {
                HStack {
                    Button { update(clip, "Rotate") { $0.rotation = $0.rotation.rotatedCounterClockwise } } label: {
                        Image(systemName: "rotate.left")
                    }
                    .help("Rotate 90° counter-clockwise")
                    Text("\(clip.video.rotation.rawValue)°").monospacedDigit().frame(width: 40)
                    Button { update(clip, "Rotate") { $0.rotation = $0.rotation.rotatedClockwise } } label: {
                        Image(systemName: "rotate.right")
                    }
                    .help("Rotate 90° clockwise")
                }
            }
            Toggle("Flip horizontally", isOn: binding(clip, "Flip", \.flipHorizontal))
            Toggle("Flip vertically", isOn: binding(clip, "Flip", \.flipVertical))
            Picker("Framing", selection: choice("Framing", \.fit)) {
                mixedItem(\.fit)
                Text("Fit (black bars)").tag(Optional(FitMode.fit))
                Text("Fill (crop edges)").tag(Optional(FitMode.fill))
            }
            let percent = { (value: Double) in String(format: "%.0f %%", value * 100) }
            let crop = 0...CropInsets.maxInset
            slider("Crop left", clip.video.crop.left, crop, percent, reset: 0, clip) { $0.video.crop.left = $1 }
            slider("Crop right", clip.video.crop.right, crop, percent, reset: 0, clip) { $0.video.crop.right = $1 }
            slider("Crop top", clip.video.crop.top, crop, percent, reset: 0, clip) { $0.video.crop.top = $1 }
            slider("Crop bottom", clip.video.crop.bottom, crop, percent, reset: 0, clip) { $0.video.crop.bottom = $1 }
        }
    }

    /// With keyframes the sliders show and change the colour at the playhead.
    private func colorSection(_ clip: Clip) -> some View {
        let playhead = ClipPlayhead(clip, project: project, time: player.currentTime.seconds)
        let animated = clip.video.animation != nil
        let time = playhead?.mediaTime
        let color = animated ? (time.map { clip.video.animation!.values(at: $0).color } ?? clip.video.color) : clip.video.color
        let tolerance = playhead?.tolerance ?? 0.01
        func colorSlider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ format: @escaping (Double) -> String,
                         reset: Double, _ keyPath: WritableKeyPath<ColorAdjustments, Double>) -> some View {
            // A keyframe belongs to this clip's media; plain colour goes to all selected clips
            // without keyframes.
            slider(title, value, range, format, reset: reset, clip, only: animated ? [clip.id] : nil) { settings, new in
                if animated, let time {
                    settings.video.animation?.update(at: time, tolerance: tolerance) { $0.color[keyPath: keyPath] = new }
                } else if !animated, settings.video.animation == nil {
                    settings.video.color[keyPath: keyPath] = new
                }
            }
            .disabled(animated && time == nil)
        }
        return Section(animated ? "Color Correction (at Playhead)" : "Color Correction") {
            colorSlider("Exposure", color.exposure, -2...2, { String(format: "%+.2f EV", $0) }, reset: 0, \.exposure)
            colorSlider("Contrast", color.contrast, 0.5...1.5, { String(format: "%.2f", $0) }, reset: 1, \.contrast)
            colorSlider("Saturation", color.saturation, 0...2, { String(format: "%.2f", $0) }, reset: 1, \.saturation)
            colorSlider("Temperature", color.temperature, -2000...2000, { String(format: "%+.0f K", $0) }, reset: 0, \.temperature)
            colorSlider("Tint", color.tint, -100...100, { String(format: "%+.0f", $0) }, reset: 0, \.tint)
            if !animated {
                Button("Reset Color") { update(clip, "Reset Color") { $0.color = ColorAdjustments() } }
                    .disabled(project.selectedClips.allSatisfy(\.video.color.isNeutral))
            } else if time == nil {
                Text("Move the playhead onto the clip to change its keyframes.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func lookSection(_ clip: Clip) -> some View {
        Section("Look") {
            Picker("Preset", selection: choice("Look", \.look)) {
                mixedItem(\.look)
                ForEach(Look.allCases) { Text($0.title).tag(Optional($0)) }
            }
            LabeledContent("LUT") {
                HStack {
                    Text(clip.video.lut?.name ?? "none").foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if clip.video.lut != nil {
                        Button("Remove") { update(clip, "Remove LUT") { $0.lut = nil } }
                    }
                    Button("Load…") { loadLUT(for: clip) }
                }
            }
            slider("Intensity", clip.video.lookIntensity, 0...1, { String(format: "%.0f %%", $0 * 100) }, reset: 1, clip) {
                $0.video.lookIntensity = $1
            }
            .disabled(project.selectedClips.allSatisfy { $0.video.look == .none && $0.video.lut == nil })
        }
    }

    private func fadeSection(_ clip: Clip) -> some View {
        let maxFade = max(min(VideoSettings.maxFade, clip.timelineDuration.seconds / 2), 0.1)
        let seconds = { (value: Double) in String(format: "%.1f s", value) }
        return Section("Fade") {
            slider("From black", min(clip.video.fadeIn, maxFade), 0...maxFade, seconds, reset: 0, clip) {
                $0.video.fadeIn = $1
            }
            slider("To black", min(clip.video.fadeOut, maxFade), 0...maxFade, seconds, reset: 0, clip) {
                $0.video.fadeOut = $1
            }
        }
    }

    // MARK: Helpers

    private func update(_ clip: Clip, _ name: String, _ change: (inout VideoSettings) -> Void) {
        project.updateClips(ids, undoName: name) { change(&$0.video) }
    }

    private func binding<Value: Equatable>(_ clip: Clip, _ name: String,
                                           _ keyPath: WritableKeyPath<VideoSettings, Value>) -> Binding<Value> {
        let ids = ids
        return Binding(get: { clip.video[keyPath: keyPath] },
                       set: { value in project.updateClips(ids, undoName: name) { $0.video[keyPath: keyPath] = value } })
    }

    /// A picker's selection: nil ("Mixed", see `mixedItem`) while the selected clips differ.
    private func choice<Value: Equatable>(_ name: String, _ keyPath: WritableKeyPath<VideoSettings, Value>) -> Binding<Value?> {
        let ids = ids
        return Binding(get: { project.commonValue(of: ids) { $0.video[keyPath: keyPath] } },
                       set: { value in
                           guard let value else { return }
                           project.updateClips(ids, undoName: name) { $0.video[keyPath: keyPath] = value }
                       })
    }

    @ViewBuilder
    private func mixedItem<Value: Hashable>(_ keyPath: KeyPath<VideoSettings, Value>) -> some View {
        if project.commonValue(of: ids, { $0.video[keyPath: keyPath] }) == nil {
            Text("Mixed").tag(Value?.none)
        }
    }

    private func slider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ format: @escaping (Double) -> String,
                        reset: Double, _ clip: Clip, only: Set<Clip.ID>? = nil,
                        apply: @escaping (inout ClipSettings, Double) -> Void) -> some View {
        let ids = only ?? ids
        return InspectorSlider(title: title, value: value, range: range, format: format, reset: reset,
                        onBegin: { project.registerUndo($0) },
                        onChange: { name, new in project.updateClips(ids, undoName: name) { apply(&$0, new) } })
    }

    private func loadLUT(for clip: Clip) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "cube") ?? .data]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let cube = try ColorCube.load(from: url)
            update(clip, "Load LUT") { $0.lut = cube }
        } catch {
            project.errorMessage = "“\(url.lastPathComponent)”: \(error.localizedDescription)"
        }
    }
}

/// How long the selected photos are shown. A drag is applied when it ends: on the way, very short
/// lengths would squeeze the titles and voice-overs over the photos for good.
private struct PhotoLengthControl: View {
    @Environment(EditorProject.self) private var project
    let photos: [Clip]
    /// Length of the photo whose value is shown, in seconds.
    let length: Double
    @State private var isDragging = false
    @State private var dragged: Double?

    var body: some View {
        let ids = Set(photos.map(\.id))
        InspectorSlider(title: "Photo length", value: dragged ?? length, range: Clip.photoLengthRange.lowerBound...20,
                        format: { String(format: "%.1f s", $0) }, reset: StillImage.defaultDuration.seconds,
                        typedRange: Clip.photoLengthRange,
                        onEnd: {
                            if let dragged { project.setPhotoLength(dragged, for: ids) }
                            dragged = nil
                            isDragging = false
                        },
                        onBegin: { _ in isDragging = true },
                        onChange: { name, new in
                            // Drags move in tenths; a typed value (it has an undo name) is exact.
                            let value = name == nil ? (new * 10).rounded() / 10 : new
                            if name == nil, isDragging {
                                dragged = value
                            } else {
                                project.setPhotoLength(value, for: ids)
                            }
                        })
        if photos.contains(where: { abs($0.timelineDuration.seconds - length) > 0.01 }) {
            LabeledContent {
                Button(String(format: "Use %.1f s for All", length)) { project.setPhotoLength(length, for: ids) }
            } label: {
                Text("The selected photos have different lengths.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
