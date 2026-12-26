import SwiftUI

/// Overlays (logos, picture-in-picture): a list of all overlays and an editor for the selected one.
struct OverlayInspector: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player

    var body: some View {
        Form {
            Section("Overlays") {
                if project.overlays.isEmpty {
                    Text("Overlays are pictures or videos shown over the main video: a logo, a watermark or picture-in-picture.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                // Top of the stack first.
                ForEach(project.overlays.reversed()) { overlay in
                    Button {
                        project.selectedOverlayID = overlay.id
                        project.selectedTitleID = nil
                        player.seek(toSeconds: overlay.start + min(overlay.layout.fadeIn, overlay.duration / 2))
                    } label: {
                        HStack {
                            Image(systemName: overlay.clip.isStill ? "photo" : "pip")
                            Text(overlay.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(Timecode.rulerLabel(seconds: overlay.start, showTenths: true))
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                    .listRowBackground(overlay.id == project.selectedOverlayID ? Color.accentColor.opacity(0.25) : nil)
                }
                Button("Add Overlay at Playhead…") { project.requestOverlayImport(at: player.currentTime.seconds) }
                    .disabled(project.isEmpty)
            }
            if let overlay = project.selectedOverlay {
                editor(overlay)
            }
        }
        .formStyle(.grouped)
    }

    /// Seconds into the overlay at the playhead (kept inside it), and how close counts as "at a keyframe".
    private func offset(in overlay: Overlay) -> Double {
        min(max(player.currentTime.seconds - overlay.start, 0), overlay.duration)
    }

    private var keyframeTolerance: Double { 0.5 / max(project.outputFormat.frameRate, 1) }

    @ViewBuilder
    private func editor(_ overlay: Overlay) -> some View {
        let layout = overlay.layout
        let percent = { (value: Double) in String(format: "%.0f %%", value * 100) }
        let seconds = { (value: Double) in String(format: "%.1f s", value) }
        let total = max(project.totalDuration.seconds, Overlay.minDuration)
        let size = project.outputFormat.size
        let outputAspect = Double(size.width) / Double(max(size.height, 1))
        let time = offset(in: overlay)
        let tolerance = keyframeTolerance
        // As seen at the playhead; with keyframes, changes set the keyframe there.
        let current = layout.values(at: time)

        Section("Placement – \(overlay.name)") {
            LabeledContent("Presets") {
                HStack(spacing: 4) {
                    ForEach(OverlayLayout.Preset.allCases) { preset in
                        Button {
                            project.updateOverlay(overlay.id, undoName: "Place Overlay") { overlay in
                                var placed = overlay.layout.resolved(at: time)
                                placed.apply(preset, aspect: overlay.clip.aspectRatio, outputAspect: outputAspect)
                                overlay.layout.update(at: time, tolerance: tolerance) {
                                    $0.centerX = placed.centerX
                                    $0.centerY = placed.centerY
                                    $0.width = placed.width
                                }
                            }
                        } label: {
                            Image(systemName: preset.systemImage)
                        }
                        .help(preset.title)
                    }
                }
                .buttonStyle(.borderless)
            }
            slider("Size", current.width, OverlayLayout.widthRange, percent, reset: nil, overlay) { overlay, value in
                overlay.layout.update(at: time, tolerance: tolerance) { $0.width = value }
            }
            slider("Horizontal", current.centerX, 0...1, percent, reset: 0.5, overlay) { overlay, value in
                overlay.layout.update(at: time, tolerance: tolerance) { $0.centerX = value }
            }
            slider("Vertical", current.centerY, 0...1, percent, reset: 0.5, overlay) { overlay, value in
                overlay.layout.update(at: time, tolerance: tolerance) { $0.centerY = value }
            }
            slider("Opacity", current.opacity, 0...1, percent, reset: 1, overlay) { overlay, value in
                overlay.layout.update(at: time, tolerance: tolerance) { $0.opacity = value }
            }
            Toggle("White frame", isOn: Binding(
                get: { layout.border },
                set: { border in project.updateOverlay(overlay.id, undoName: "Overlay Frame") { $0.layout.border = border } }))
        }
        animationSection(overlay, time: time)
        greenScreenSection(overlay)
        StabilizationSection(video: overlay.clip.video, isMovie: !overlay.clip.showsSinglePicture,
                             covers: EditorProject.stabilizationCovers(overlay.clip),
                             onAnalyze: { Task { await project.stabilizeOverlay(overlay.id) } },
                             onBegin: { project.registerUndo($0) },
                             onChange: { name, change in
                                 project.updateOverlay(overlay.id, undoName: name) { change(&$0.clip.video) }
                             })
        PrivacyBlurSection(video: overlay.clip.video, onBegin: { project.registerUndo($0) },
                           onChange: { name, change in
                               project.updateOverlay(overlay.id, undoName: name) { change(&$0.clip.video) }
                           })
        Section("Timing") {
            slider("Start", overlay.start, 0...max(total - Overlay.minDuration, 0.01), seconds, reset: nil, overlay) {
                $0.start = $1
            }
            let maxLength = min(overlay.clip.duration.seconds - overlay.clip.sourceRange.start.seconds, total - overlay.start)
            slider("Length", overlay.duration, Overlay.minDuration...max(maxLength, Overlay.minDuration + 0.01), seconds,
                   reset: nil, overlay) {
                $0.clip.sourceRange.duration = Timecode.time(seconds: $1)
            }
            slider("Fade in", layout.fadeIn, 0...3, seconds, reset: 0, overlay) { $0.layout.fadeIn = $1 }
            slider("Fade out", layout.fadeOut, 0...3, seconds, reset: 0, overlay) { $0.layout.fadeOut = $1 }
        }
        if overlay.clip.hasAudio {
            Section("Sound") {
                Toggle("Play overlay sound", isOn: Binding(
                    get: { !overlay.clip.audio.isMuted },
                    set: { on in project.updateOverlay(overlay.id, undoName: on ? "Unmute Overlay" : "Mute Overlay") {
                        $0.clip.audio.isMuted = !on
                    } }))
                slider("Volume", overlay.clip.audio.gainDB, AudioSettings.gainRange, { String(format: "%+.1f dB", $0) },
                       reset: 0, overlay) { $0.clip.audio.gainDB = $1 }
                    .disabled(overlay.clip.audio.isMuted)
            }
        }
        Section {
            HStack {
                Button("Bring Forward") { project.restack(overlay.id, by: 1) }
                    .disabled(project.overlays.last?.id == overlay.id)
                Button("Send Backward") { project.restack(overlay.id, by: -1) }
                    .disabled(project.overlays.first?.id == overlay.id)
            }
            Button("Remove Overlay", role: .destructive) { project.removeOverlay(overlay.id) }
        }
    }

    /// Keyframes: position, size and opacity change over time.
    @ViewBuilder
    private func animationSection(_ overlay: Overlay, time: Double) -> some View {
        let layout = overlay.layout
        let tolerance = keyframeTolerance
        let inside = player.currentTime.seconds >= overlay.start - tolerance
            && player.currentTime.seconds <= overlay.end + tolerance
        Section("Animation") {
            if let frames = layout.keyframes, !frames.isEmpty {
                ForEach(Array(frames.enumerated()), id: \.offset) { index, frame in
                    HStack {
                        Image(systemName: "diamond.fill")
                            .foregroundStyle(abs(frame.time - time) <= tolerance && inside ? Color.yellow : Color.secondary)
                        Button(Timecode.rulerLabel(seconds: overlay.start + frame.time, showTenths: true)) {
                            player.seek(toSeconds: overlay.start + frame.time)
                        }
                        .buttonStyle(.link)
                        .monospacedDigit()
                        Text(String(format: "%.0f %% · %.0f, %.0f", frame.width * 100, frame.centerX * 100, frame.centerY * 100))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            project.updateOverlay(overlay.id, undoName: "Remove Keyframe") { $0.layout.removeKeyframe(at: index) }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove this keyframe")
                    }
                }
                Text("Changing the placement at the playhead sets a keyframe there.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Keyframes make the overlay move, grow or fade over time: add one, move the playhead, then change the placement.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Add Keyframe at Playhead") {
                    project.updateOverlay(overlay.id, undoName: "Add Keyframe") { $0.layout.addKeyframe(at: time, tolerance: tolerance) }
                }
                .disabled(!inside)
                if layout.isAnimated {
                    Button("Remove All") {
                        project.updateOverlay(overlay.id, undoName: "Remove Keyframes") {
                            $0.layout.removeAllKeyframes(keepingValuesAt: time)
                        }
                    }
                }
            }
            FollowControls(target: .overlay(overlay.id), isFollowing: layout.follow != nil)
        }
    }

    /// Chroma key: makes a green or blue background transparent.
    @ViewBuilder
    private func greenScreenSection(_ overlay: Overlay) -> some View {
        let percent = { (value: Double) in String(format: "%.0f %%", value * 100) }
        Section("Background") {
            Toggle("Remove the background behind people", isOn: Binding(
                get: { overlay.clip.video.removesBackground == true },
                set: { on in
                    project.updateOverlay(overlay.id, undoName: on ? "Remove Background" : "Keep Background") {
                        $0.clip.video.removesBackground = on ? true : nil
                    }
                }))
                .help("Finds the people in the picture and makes everything else transparent; no green screen needed.")
        }
        Section("Green Screen") {
            Toggle("Remove background colour", isOn: Binding(
                get: { overlay.clip.video.chromaKey != nil },
                set: { on in
                    project.updateOverlay(overlay.id, undoName: on ? "Green Screen" : "No Green Screen") {
                        $0.clip.video.chromaKey = on ? ChromaKey() : nil
                    }
                }))
            if let key = overlay.clip.video.chromaKey {
                Picker("Background", selection: Binding(
                    get: { key.color },
                    set: { color in project.updateOverlay(overlay.id, undoName: "Key Colour") { $0.clip.video.chromaKey?.color = color } })) {
                    ForEach(ChromaKey.KeyColor.allCases) { Text($0.title).tag($0) }
                }
                slider("Tolerance", key.tolerance, 0...1, percent, reset: ChromaKey().tolerance, overlay) {
                    $0.clip.video.chromaKey?.tolerance = $1
                }
                slider("Softness", key.softness, 0...1, percent, reset: ChromaKey().softness, overlay) {
                    $0.clip.video.chromaKey?.softness = $1
                }
                slider("Spill removal", key.spillSuppression, 0...1, percent, reset: ChromaKey().spillSuppression, overlay) {
                    $0.clip.video.chromaKey?.spillSuppression = $1
                }
            } else {
                Text("For footage filmed in front of a green or blue screen: the background disappears and the video below shows.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func slider(_ name: String, _ value: Double, _ range: ClosedRange<Double>, _ format: @escaping (Double) -> String,
                        reset: Double?, _ overlay: Overlay, apply: @escaping (inout Overlay, Double) -> Void) -> some View {
        InspectorSlider(title: name, value: value, range: range, format: format, reset: reset,
                        onBegin: { project.registerUndo($0) },
                        onChange: { undoName, new in project.updateOverlay(overlay.id, undoName: undoName) { apply(&$0, new) } })
    }
}
