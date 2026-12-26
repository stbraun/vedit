import CoreMedia
import SwiftUI

/// Side panel for audio: the selected clip's levels, loudness normalization, the music track,
/// voice-overs and ducking.
struct AudioInspector: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player

    var body: some View {
        Form {
            clipSection
            if let clip = project.selectedClip, clip.playsAudio,
               let playhead = ClipPlayhead(clip, project: project, time: player.currentTime.seconds) {
                VolumeKeyframesSection(settings: clip.audio, playheadMedia: playhead.mediaTime, tolerance: playhead.tolerance,
                                       timelineTime: playhead.timelineTime(ofMedia:),
                                       onBegin: { project.registerUndo($0) },
                                       onChange: { name, change in project.updateAudio(of: clip.id, undoName: name, change) })
            }
            normalizationSection
            musicSection
            VoiceOverSections()
            if let voiceOver = project.selectedVoiceOver {
                let time = player.currentTime.seconds
                let inside = time >= voiceOver.start - 1e-6 && time <= voiceOver.end + 1e-6
                let sourceStart = voiceOver.sourceRange.start.seconds
                VolumeKeyframesSection(settings: voiceOver.audio,
                                       playheadMedia: inside ? sourceStart + time - voiceOver.start : nil,
                                       tolerance: 1.0 / 60,
                                       timelineTime: { voiceOver.start + $0 - sourceStart },
                                       onBegin: { project.registerUndo($0) },
                                       onChange: { name, change in
                                           project.updateVoiceOver(voiceOver.id, undoName: name) { change(&$0.audio) }
                                       })
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Clip

    @ViewBuilder
    private var clipSection: some View {
        Section {
            if let clip = project.selectedClip {
                if clip.playsAudio {
                    AudioControls(
                        settings: clip.audio,
                        maxFade: min(AudioSettings.maxFade, clip.timelineDuration.seconds / 2),
                        onBeginEdit: { project.registerUndo($0) },
                        onChange: { name, change in project.updateAudio(of: clip.id, undoName: name, change) })
                    AudioCleanupControls(
                        settings: clip.audio,
                        onBeginEdit: { project.registerUndo($0) },
                        onChange: { name, change in project.updateAudio(of: clip.id, undoName: name, change) })
                    LabeledContent("Loudness") {
                        Text(loudnessText(url: clip.url, range: clip.sourceRange,
                                          normalizationDB: project.normalizationGainDB(for: clip)))
                            .foregroundStyle(.secondary)
                    }
                    splitEditControls(clip)
                } else if clip.isFreezeFrame {
                    Text("A freeze frame has no sound.").foregroundStyle(.secondary)
                } else if clip.isReversed, clip.hasAudio {
                    Text("A clip playing backwards has no sound.").foregroundStyle(.secondary)
                } else {
                    Text("This clip has no sound.").foregroundStyle(.secondary)
                }
            } else {
                Text("Select a clip in the timeline to adjust its sound.").foregroundStyle(.secondary)
            }
        } header: {
            Text(project.selectedClip.map { "Clip Audio – \($0.name)" } ?? "Clip Audio")
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    /// J- and L-cuts at the cut to the next clip, and detaching the sound.
    @ViewBuilder
    private func splitEditControls(_ clip: Clip) -> some View {
        let index = project.clips.firstIndex { $0.id == clip.id } ?? 0
        let isLast = index == project.clips.count - 1
        if !isLast, clip.transition == nil {
            let effective = TimelineLayout.audioCutOffset(after: index, in: project.clips)
            InspectorSlider(title: "Split edit", value: clip.audioCutOffset ?? 0, range: -3...3,
                            format: { value in
                                value == 0 ? "cut" : String(format: value < 0 ? "J %.1f s" : "L %.1f s", abs(value))
                            },
                            reset: 0, onBegin: { project.registerUndo($0) },
                            onChange: { name, value in
                                let snapped = (value * 10).rounded() / 10
                                project.updateClip(clip.id, undoName: name) { $0.audioCutOffset = snapped == 0 ? nil : snapped }
                            })
            Text(effective == 0 && (clip.audioCutOffset ?? 0) != 0
                 ? "Not possible here: the media has no more sound before or after the cut."
                 : "Left: the next clip's sound starts early (J-cut). Right: this clip's sound goes on under the next clip (L-cut).")
                .font(.caption).foregroundStyle(.secondary)
        }
        Button("Detach Audio") { Task { await project.detachAudio(clip.id) } }
            .disabled(project.detachProblem(clip.id) != nil)
            .help(project.detachProblem(clip.id) ?? "Move the sound to its own item under the clips, to move or trim it separately.")
    }

    // MARK: Normalization

    private var normalizationSection: some View {
        Section("Loudness Normalization") {
            Toggle("Normalize loudness", isOn: Binding(
                get: { project.normalization.isEnabled },
                set: { enabled in
                    var value = project.normalization
                    value.isEnabled = enabled
                    project.setNormalization(value)
                }))
            Picker("Target", selection: Binding(
                get: { project.normalization.targetLUFS },
                set: { target in
                    var value = project.normalization
                    value.targetLUFS = target
                    project.setNormalization(value)
                })) {
                ForEach(Normalization.targets) { Text($0.label).tag($0.lufs) }
            }
            .disabled(!project.normalization.isEnabled)
            Text("Brings every clip and the music to the same perceived loudness (EBU R128). "
                 + "Boosts are limited so peaks stay below \(Int(Normalization.peakCeilingDBFS)) dBFS. "
                 + "Volume settings apply on top.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Music

    @ViewBuilder
    private var musicSection: some View {
        Section("Background Music") {
            if let music = project.music {
                LabeledContent("File") {
                    Text(music.name).lineLimit(1).truncationMode(.middle)
                }
                LabeledContent("Length") {
                    Text(String(format: "%.1f s", music.duration.seconds)).monospacedDigit()
                }
                AudioControls(
                    settings: music.audio,
                    maxFade: AudioSettings.maxFade,
                    onBeginEdit: { project.registerUndo($0) },
                    onChange: { name, change in project.updateMusic(undoName: name) { change(&$0.audio) } })
                AudioCleanupControls(
                    settings: music.audio,
                    onBeginEdit: { project.registerUndo($0) },
                    onChange: { name, change in project.updateMusic(undoName: name) { change(&$0.audio) } })
                Toggle("Loop until the video ends", isOn: Binding(
                    get: { music.loops },
                    set: { loops in project.updateMusic(undoName: "Loop Music") { $0.loops = loops } }))
                LabeledContent("Loudness") {
                    Text(loudnessText(url: music.url, range: CMTimeRange(start: .zero, duration: music.duration),
                                      normalizationDB: project.normalizationGainDB(for: music)))
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Replace…") { project.requestImport(.music) }
                    Spacer()
                    Button("Remove", role: .destructive) { project.removeMusic() }
                }
            } else {
                Text("Add a music file. It plays from the start and is cut at the end of the video.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Add Music…") { project.requestImport(.music) }
                    .disabled(project.isEmpty)
            }
        }
    }

    private func loudnessText(url: URL, range: CMTimeRange, normalizationDB: Double) -> String {
        switch project.analyses.state(for: url) {
        case .ready(let analysis):
            guard let lufs = analysis.integratedLoudness(from: range.start.seconds, to: range.end.seconds) else {
                return "silent"
            }
            var text = String(format: "%.1f LUFS", lufs)
            if project.normalization.isEnabled { text += String(format: ", normalized %+.1f dB", normalizationDB) }
            return text
        case .unavailable(let reason): return reason
        case .analyzing, nil: return "analyzing…"
        }
    }
}

/// Volume, mute and fades for one audio source.
private struct AudioControls: View {
    let settings: AudioSettings
    let maxFade: Double
    /// Called once when a slider drag starts, with the undo action name.
    let onBeginEdit: (String) -> Void
    /// Applies a change; the name is set for discrete changes (record undo), nil during drags.
    let onChange: (String?, (inout AudioSettings) -> Void) -> Void

    var body: some View {
        slider("Volume", value: settings.gainDB, range: AudioSettings.gainRange, format: "%+.1f dB",
               reset: 0) { $0.gainDB = $1 }
        Toggle("Mute", isOn: Binding(
            get: { settings.isMuted },
            set: { muted in onChange(muted ? "Mute" : "Unmute") { $0.isMuted = muted } }))
        slider("Fade in", value: min(settings.fadeIn, maxFade), range: 0...max(maxFade, 0.1), format: "%.1f s",
               reset: 0) { $0.fadeIn = $1 }
        slider("Fade out", value: min(settings.fadeOut, maxFade), range: 0...max(maxFade, 0.1), format: "%.1f s",
               reset: 0) { $0.fadeOut = $1 }
    }

    private func slider(_ title: String, value: Double, range: ClosedRange<Double>, format: String,
                        reset: Double, apply: @escaping (inout AudioSettings, Double) -> Void) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: Binding(get: { value }, set: { new in onChange(nil) { apply(&$0, new) } }),
                       in: range) { editing in
                    if editing { onBeginEdit(title) }
                }
                Text(String(format: format, value))
                    .monospacedDigit()
                    .frame(width: 64, alignment: .trailing)
                    .onTapGesture(count: 2) { onChange(title) { apply(&$0, reset) } }
                    .help("Double-click to reset")
            }
        }
    }
}

/// EQ, noise reduction and compression for one audio source, with a voice preset.
struct AudioCleanupControls: View {
    let settings: AudioSettings
    let onBeginEdit: (String) -> Void
    let onChange: (String?, (inout AudioSettings) -> Void) -> Void
    @State private var isExpanded = false

    private var cleanup: AudioCleanup { settings.cleanup ?? AudioCleanup() }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Picker("Preset", selection: Binding(
                get: { cleanup == .voice ? "voice" : cleanup.isNeutral ? "none" : "custom" },
                set: { preset in
                    switch preset {
                    case "voice": set("Enhance Voice") { $0 = .voice }
                    case "none": set("Remove Cleanup") { $0 = AudioCleanup() }
                    default: break
                    }
                })) {
                Text("None").tag("none")
                Text("Enhance voice").tag("voice")
                if cleanup != .voice && !cleanup.isNeutral { Text("Custom").tag("custom") }
            }
            Toggle("Low cut (rumble below 80 Hz)", isOn: Binding(
                get: { cleanup.lowCut }, set: { on in set("Low Cut") { $0.lowCut = on } }))
            slider("Bass", cleanup.lowGainDB, AudioCleanup.gainRange, "%+.0f dB") { $0.lowGainDB = $1 }
            slider("Presence", cleanup.midGainDB, AudioCleanup.gainRange, "%+.0f dB") { $0.midGainDB = $1 }
            slider("Treble", cleanup.highGainDB, AudioCleanup.gainRange, "%+.0f dB") { $0.highGainDB = $1 }
            slider("Noise reduction", cleanup.noiseReduction, 0...1, "%.0f %%", scale: 100) { $0.noiseReduction = $1 }
            slider("Compression", cleanup.compression, 0...1, "%.0f %%", scale: 100) { $0.compression = $1 }
            Text("Noise reduction lowers steady background noise between words; compression evens out loud and quiet parts.")
                .font(.caption).foregroundStyle(.secondary)
        } label: {
            HStack {
                Text("Cleanup & EQ")
                Spacer()
                if !cleanup.isNeutral {
                    Text(cleanup == .voice ? "Enhance voice" : "on").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func set(_ undoName: String?, _ change: (inout AudioCleanup) -> Void) {
        onChange(undoName) { settings in
            var cleanup = settings.cleanup ?? AudioCleanup()
            change(&cleanup)
            settings.cleanup = cleanup.isNeutral ? nil : cleanup
        }
    }

    private func slider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ format: String,
                        scale: Double = 1, apply: @escaping (inout AudioCleanup, Double) -> Void) -> some View {
        InspectorSlider(title: title, value: value, range: range, format: { String(format: format, $0 * scale) },
                        reset: 0, onBegin: { onBeginEdit($0) },
                        onChange: { undoName, new in set(undoName) { apply(&$0, new) } })
    }
}
