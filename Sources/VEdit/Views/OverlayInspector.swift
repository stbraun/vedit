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

    @ViewBuilder
    private func editor(_ overlay: Overlay) -> some View {
        let layout = overlay.layout
        let percent = { (value: Double) in String(format: "%.0f %%", value * 100) }
        let seconds = { (value: Double) in String(format: "%.1f s", value) }
        let total = max(project.totalDuration.seconds, Overlay.minDuration)
        let size = project.outputFormat.size
        let outputAspect = Double(size.width) / Double(max(size.height, 1))

        Section("Placement – \(overlay.name)") {
            LabeledContent("Presets") {
                HStack(spacing: 4) {
                    ForEach(OverlayLayout.Preset.allCases) { preset in
                        Button {
                            project.updateOverlay(overlay.id, undoName: "Place Overlay") {
                                $0.layout.apply(preset, aspect: overlay.clip.aspectRatio, outputAspect: outputAspect)
                            }
                        } label: {
                            Image(systemName: preset.systemImage)
                        }
                        .help(preset.title)
                    }
                }
                .buttonStyle(.borderless)
            }
            slider("Size", layout.width, OverlayLayout.widthRange, percent, reset: nil, overlay) { $0.layout.width = $1 }
            slider("Horizontal", layout.centerX, 0...1, percent, reset: 0.5, overlay) { $0.layout.centerX = $1 }
            slider("Vertical", layout.centerY, 0...1, percent, reset: 0.5, overlay) { $0.layout.centerY = $1 }
            slider("Opacity", layout.opacity, 0...1, percent, reset: 1, overlay) { $0.layout.opacity = $1 }
            Toggle("White frame", isOn: Binding(
                get: { layout.border },
                set: { border in project.updateOverlay(overlay.id, undoName: "Overlay Frame") { $0.layout.border = border } }))
        }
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

    private func slider(_ name: String, _ value: Double, _ range: ClosedRange<Double>, _ format: @escaping (Double) -> String,
                        reset: Double?, _ overlay: Overlay, apply: @escaping (inout Overlay, Double) -> Void) -> some View {
        InspectorSlider(title: name, value: value, range: range, format: format, reset: reset,
                        onBegin: { project.registerUndo($0) },
                        onChange: { undoName, new in project.updateOverlay(overlay.id, undoName: undoName) { apply(&$0, new) } })
    }
}
