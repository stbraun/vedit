import AppKit
import SwiftUI

/// Picture settings of the selected clip: speed, transition, transform, colour, look and fades.
struct VideoInspector: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player

    var body: some View {
        Form {
            if let clip = project.selectedClip {
                timingSection(clip)
                motionSection(clip)
                transformSection(clip)
                colorSection(clip)
                PictureKeyframesSection(clip: clip)
                GradingSection(clip: clip)
                lookSection(clip)
                PictureFinishSection(video: clip.video, onBegin: { project.registerUndo($0) },
                                     onChange: { name, change in project.updateVideo(of: clip.id, undoName: name, change) })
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
                        project.updateClip(clip.id, undoName: "Reset Picture") {
                            $0.video = VideoSettings()
                            $0.speed = 1
                            $0.speedRamp = nil
                            $0.transition = nil
                        }
                    }
                    .disabled(clip.video.isNeutral && !clip.changesSpeed && clip.transition == nil)
                }
            } else {
                Text("Select a clip in the timeline to adjust its picture.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Sections

    private func timingSection(_ clip: Clip) -> some View {
        let index = project.clips.firstIndex { $0.id == clip.id } ?? 0
        let hasNext = index + 1 < project.clips.count
        return Section("Speed & Transition – \(clip.name)") {
            if let freeze = clip.freezeDuration {
                slider("Freeze length", freeze, Clip.freezeRange.lowerBound...20, { String(format: "%.1f s", $0) },
                       reset: 2, clip) { $0.freezeDuration = $1 }
            } else {
                SpeedControls(clip: clip)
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
            LabeledContent("Length on timeline") {
                Text(Timecode.string(for: clip.timelineDuration, fps: project.outputFormat.frameRate)).monospacedDigit()
            }
            Picker("Transition to next", selection: Binding(
                get: { clip.transition?.kind },
                set: { kind in
                    project.updateClip(clip.id, undoName: "Transition") { settings in
                        if let kind {
                            settings.transition = Transition(kind: kind, duration: settings.transition?.duration ?? 1)
                        } else {
                            settings.transition = nil
                        }
                    }
                })) {
                Text("None (cut)").tag(Transition.Kind?.none)
                ForEach(Transition.Kind.allCases) { Text($0.title).tag(Optional($0)) }
            }
            .disabled(!hasNext)
            if let transition = clip.transition, hasNext {
                slider("Duration", transition.duration, Transition.durationRange, { String(format: "%.1f s", $0) },
                       reset: 1, clip) { $0.transition?.duration = $1 }
                let effective = TimelineLayout.transitionDuration(after: index, in: project.clips)
                if effective < transition.duration - 0.01 {
                    Text(String(format: "Limited to %.1f s (half of the shorter clip).", effective))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !hasNext {
                Text("The last clip has no next clip to transition to.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Ken Burns: pan and zoom from a start framing to an end framing.
    @ViewBuilder
    private func motionSection(_ clip: Clip) -> some View {
        Section("Pan & Zoom (Ken Burns)") {
            if clip.video.animation != nil {
                Text("Keyframes set the zoom and position of this clip (see Keyframes).")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
            Toggle("Pan and zoom", isOn: Binding(
                get: { clip.video.motion != nil },
                set: { on in update(clip, on ? "Pan and Zoom" : "No Pan and Zoom") { $0.motion = on ? Motion() : nil } }))
            if let motion = clip.video.motion {
                LabeledContent("Presets") {
                    Menu("Choose") {
                        ForEach(Motion.Preset.allCases) { preset in
                            Button(preset.title) { update(clip, preset.title) { $0.motion = Motion(preset) } }
                        }
                    }
                    .fixedSize()
                }
                framingSliders("Start", motion.start, clip) { $0.start = $1 }
                framingSliders("End", motion.end, clip) { $0.end = $1 }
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
                                set: @escaping (inout Motion, Motion.Framing) -> Void) -> some View {
        let percent = { (value: Double) in String(format: "%.0f %%", value * 100) }
        let shown = framing.clamped
        slider("\(name) zoom", shown.zoom, Motion.zoomRange, percent, reset: 1, clip) { settings, zoom in
            guard var motion = settings.video.motion else { return }
            var new = shown
            new.zoom = zoom
            set(&motion, new.clamped)
            settings.video.motion = motion
        }
        slider("\(name) horizontal", shown.centerX, 0...1, percent, reset: 0.5, clip) { settings, x in
            guard var motion = settings.video.motion else { return }
            var new = shown
            new.centerX = x
            set(&motion, new.clamped)
            settings.video.motion = motion
        }
        .disabled(shown.zoom <= 1.001)
        slider("\(name) vertical", shown.centerY, 0...1, percent, reset: 0.5, clip) { settings, y in
            guard var motion = settings.video.motion else { return }
            var new = shown
            new.centerY = y
            set(&motion, new.clamped)
            settings.video.motion = motion
        }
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
            Picker("Framing", selection: binding(clip, "Framing", \.fit)) {
                Text("Fit (black bars)").tag(FitMode.fit)
                Text("Fill (crop edges)").tag(FitMode.fill)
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
            slider(title, value, range, format, reset: reset, clip) { settings, new in
                if animated, let time {
                    settings.video.animation?.update(at: time, tolerance: tolerance) { $0.color[keyPath: keyPath] = new }
                } else if !animated {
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
                    .disabled(color.isNeutral)
            } else if time == nil {
                Text("Move the playhead onto the clip to change its keyframes.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func lookSection(_ clip: Clip) -> some View {
        Section("Look") {
            Picker("Preset", selection: binding(clip, "Look", \.look)) {
                ForEach(Look.allCases) { Text($0.title).tag($0) }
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
            .disabled(clip.video.look == .none && clip.video.lut == nil)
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
        project.updateVideo(of: clip.id, undoName: name, change)
    }

    private func binding<Value: Equatable>(_ clip: Clip, _ name: String,
                                           _ keyPath: WritableKeyPath<VideoSettings, Value>) -> Binding<Value> {
        Binding(get: { clip.video[keyPath: keyPath] },
                set: { value in project.updateVideo(of: clip.id, undoName: name) { $0[keyPath: keyPath] = value } })
    }

    private func slider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ format: @escaping (Double) -> String,
                        reset: Double, _ clip: Clip, apply: @escaping (inout ClipSettings, Double) -> Void) -> some View {
        InspectorSlider(title: title, value: value, range: range, format: format, reset: reset,
                        onBegin: { project.registerUndo($0) },
                        onChange: { name, new in project.updateClip(clip.id, undoName: name) { apply(&$0, new) } })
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
