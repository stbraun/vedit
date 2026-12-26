import SwiftUI

/// Starting and stopping a voice-over recording (inspector button and Clip menu).
@MainActor
enum VoiceOverRecording {
    /// User setting: play the video while recording, to speak along with it.
    static let playsVideoKey = "voiceOverPlaysVideo"

    static func toggle(project: EditorProject, player: PlayerController, recorder: VoiceOverRecorder) {
        if recorder.isRecording {
            finish(project: project, player: player, recorder: recorder)
        } else {
            start(project: project, player: player, recorder: recorder)
        }
    }

    static func start(project: EditorProject, player: PlayerController, recorder: VoiceOverRecorder) {
        let time = player.currentTime.seconds
        guard !project.isEmpty, time < project.totalDuration.seconds - VoiceOver.minDuration else {
            project.errorMessage = "Move the playhead to where the voice-over should start (before the end of the video)."
            return
        }
        Task {
            do {
                try await recorder.start(at: time)
                if UserDefaults.standard.object(forKey: playsVideoKey) as? Bool ?? true { player.play() }
            } catch {
                project.errorMessage = error.localizedDescription
            }
        }
    }

    static func finish(project: EditorProject, player: PlayerController, recorder: VoiceOverRecorder) {
        if player.isPlaying { player.pause() }
        guard let recording = recorder.stop() else { return }
        Task {
            await project.addVoiceOver(url: recording.url, at: recording.start, undoName: "Record Voice-over")
            project.inspectorTab = .audio
        }
    }
}

/// Audio inspector sections: voice-overs (record, add, edit) and ducking.
struct VoiceOverSections: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player
    @Environment(VoiceOverRecorder.self) private var recorder
    @AppStorage(VoiceOverRecording.playsVideoKey) private var playsVideo = true

    var body: some View {
        Section("Voice-over") {
            recordingControls
            ForEach(project.voiceOvers) { voiceOver in
                Button {
                    project.selectedVoiceOverID = voiceOver.id
                    player.seek(toSeconds: voiceOver.start)
                } label: {
                    HStack {
                        Image(systemName: "mic")
                        Text(voiceOver.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(Timecode.rulerLabel(seconds: voiceOver.start, showTenths: true))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, 2)
                .listRowBackground(voiceOver.id == project.selectedVoiceOverID ? Color.accentColor.opacity(0.25) : nil)
            }
            Button("Add Audio File at Playhead…") { project.requestVoiceOverImport(at: player.currentTime.seconds) }
                .disabled(project.isEmpty || recorder.isRecording)
        }
        if let voiceOver = project.selectedVoiceOver {
            selectedSection(voiceOver)
        }
        if !project.voiceOvers.isEmpty {
            duckingSection
        }
    }

    @ViewBuilder
    private var recordingControls: some View {
        if recorder.isRecording {
            HStack {
                Image(systemName: "record.circle.fill").foregroundStyle(.red)
                Text(String(format: "Recording %.1f s", recorder.elapsed)).monospacedDigit()
                Spacer()
                Button("Stop") { VoiceOverRecording.finish(project: project, player: player, recorder: recorder) }
                    .keyboardShortcut(.cancelAction)
            }
            ProgressView(value: min(recorder.level * 3, 1))
                .tint(recorder.level > 0.3 ? .orange : .green)
                .help("Microphone level")
        } else {
            Button {
                VoiceOverRecording.start(project: project, player: player, recorder: recorder)
            } label: {
                Label("Record at Playhead", systemImage: "mic.circle")
            }
            .disabled(project.isEmpty)
            Toggle("Play the video while recording", isOn: $playsVideo)
            Text("Use headphones, so the microphone doesn't pick up the video's sound. "
                 + "Recordings are kept in Movies › VEdit › Voice-overs.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func selectedSection(_ voiceOver: VoiceOver) -> some View {
        Section {
            LabeledContent("Length") {
                Text(String(format: "%.1f s of %.1f s", voiceOver.duration, voiceOver.fileDuration.seconds)).monospacedDigit()
            }
            slider("Volume", voiceOver.audio.gainDB, AudioSettings.gainRange, "%+.1f dB", reset: 0, voiceOver) {
                $0.audio.gainDB = $1
            }
            Toggle("Mute", isOn: Binding(
                get: { voiceOver.audio.isMuted },
                set: { muted in
                    project.updateVoiceOver(voiceOver.id, undoName: muted ? "Mute" : "Unmute") { $0.audio.isMuted = muted }
                }))
            let maxFade = max(min(AudioSettings.maxFade, voiceOver.duration / 2), 0.1)
            slider("Fade in", min(voiceOver.audio.fadeIn, maxFade), 0...maxFade, "%.1f s", reset: 0, voiceOver) {
                $0.audio.fadeIn = $1
            }
            slider("Fade out", min(voiceOver.audio.fadeOut, maxFade), 0...maxFade, "%.1f s", reset: 0, voiceOver) {
                $0.audio.fadeOut = $1
            }
            AudioCleanupControls(
                settings: voiceOver.audio,
                onBeginEdit: { project.registerUndo($0) },
                onChange: { name, change in project.updateVoiceOver(voiceOver.id, undoName: name) { change(&$0.audio) } })
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([voiceOver.url]) }
                Spacer()
                Button("Remove", role: .destructive) { project.removeVoiceOver(voiceOver.id) }
            }
        } header: {
            Text("Selected Voice-over – \(voiceOver.name)").lineLimit(1).truncationMode(.middle)
        }
    }

    private var duckingSection: some View {
        let ducking = project.ducking
        func set(_ undoName: String?, _ change: (inout Ducking) -> Void) {
            var value = project.ducking
            change(&value)
            project.setDucking(value, undoName: undoName)
        }
        return Section("Ducking") {
            Toggle("Lower the music under voice-overs", isOn: Binding(
                get: { ducking.isEnabled },
                set: { on in set(on ? "Ducking On" : "Ducking Off") { $0.isEnabled = on } }))
            if ducking.isEnabled {
                InspectorSlider(title: "Amount", value: ducking.amountDB, range: Ducking.amountRange,
                                format: { String(format: "%.0f dB", $0) }, reset: Ducking().amountDB,
                                onBegin: { project.registerUndo("Ducking \($0)") },
                                onChange: { undoName, value in set(undoName.map { "Ducking \($0)" }) { $0.amountDB = value } })
                InspectorSlider(title: "Ramp", value: ducking.ramp, range: Ducking.rampRange,
                                format: { String(format: "%.1f s", $0) }, reset: Ducking().ramp,
                                onBegin: { project.registerUndo("Ducking \($0)") },
                                onChange: { undoName, value in set(undoName.map { "Ducking \($0)" }) { $0.ramp = value } })
                Toggle("Also lower the clips' own sound", isOn: Binding(
                    get: { ducking.includesClipSound },
                    set: { on in set("Duck Clip Sound") { $0.includesClipSound = on } }))
            }
        }
    }

    private func slider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ format: String, reset: Double,
                        _ voiceOver: VoiceOver, apply: @escaping (inout VoiceOver, Double) -> Void) -> some View {
        InspectorSlider(title: title, value: value, range: range, format: { String(format: format, $0) }, reset: reset,
                        onBegin: { project.registerUndo($0) },
                        onChange: { undoName, new in
                            project.updateVoiceOver(voiceOver.id, undoName: undoName) { apply(&$0, new) }
                        })
    }
}
