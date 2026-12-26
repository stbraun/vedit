import AppKit
import SwiftUI

/// Picture settings of the selected clip: speed, transition, transform, colour, look and fades.
struct VideoInspector: View {
    @Environment(EditorProject.self) private var project

    var body: some View {
        Form {
            if let clip = project.selectedClip {
                timingSection(clip)
                transformSection(clip)
                colorSection(clip)
                lookSection(clip)
                fadeSection(clip)
                Section {
                    Button("Reset All Picture Settings") {
                        project.updateClip(clip.id, undoName: "Reset Picture") {
                            $0.video = VideoSettings()
                            $0.speed = 1
                            $0.transition = nil
                        }
                    }
                    .disabled(clip.video.isNeutral && clip.speed == 1 && clip.transition == nil)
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
            Picker("Speed", selection: Binding(
                get: { clip.speed },
                set: { speed in project.updateClip(clip.id, undoName: "Speed") { $0.speed = speed } })) {
                ForEach(Speed.presets, id: \.self) { Text(Speed.label($0)).tag($0) }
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

    private func colorSection(_ clip: Clip) -> some View {
        let color = clip.video.color
        return Section("Color Correction") {
            slider("Exposure", color.exposure, -2...2, { String(format: "%+.2f EV", $0) }, reset: 0, clip) {
                $0.video.color.exposure = $1
            }
            slider("Contrast", color.contrast, 0.5...1.5, { String(format: "%.2f", $0) }, reset: 1, clip) {
                $0.video.color.contrast = $1
            }
            slider("Saturation", color.saturation, 0...2, { String(format: "%.2f", $0) }, reset: 1, clip) {
                $0.video.color.saturation = $1
            }
            slider("Temperature", color.temperature, -2000...2000, { String(format: "%+.0f K", $0) }, reset: 0, clip) {
                $0.video.color.temperature = $1
            }
            slider("Tint", color.tint, -100...100, { String(format: "%+.0f", $0) }, reset: 0, clip) {
                $0.video.color.tint = $1
            }
            Button("Reset Color") { update(clip, "Reset Color") { $0.color = ColorAdjustments() } }
                .disabled(color.isNeutral)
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
