import AppKit
import SwiftUI

/// Asks for the target format, then joins all clips and writes them to one .mov or .mp4 file.
struct ExportSheet: View {
    @Environment(EditorProject.self) private var project
    @Environment(\.dismiss) private var dismiss
    @State private var exporter = Exporter()
    @State private var preset: ExportPreset = .h264
    @AppStorage("exportContainer") private var container: ExportContainer = .mov
    @AppStorage("exportSubtitleTrack") private var includesSubtitleTrack = true
    @AppStorage("exportChapters") private var includesChapters = true

    /// Burnt-in subtitles are already in the picture; they aren't offered as a track as well.
    private var offersSubtitleTrack: Bool { !project.subtitles.isEmpty && !project.captions.style.burnIn }

    private var extras: MovieExtras {
        MovieExtras(subtitles: offersSubtitleTrack && includesSubtitleTrack ? project.subtitles : [],
                    chapters: includesChapters ? project.chapters : [])
    }

    private var format: OutputFormat { project.outputFormat }
    private var automatic: OutputFormat { OutputFormat.automatic(for: project.clips) }
    private var clipsMatch: Bool {
        SequenceBuilder.isPassthroughCompatible(project.clips, format: automatic)
    }
    private var videoCanPassthrough: Bool {
        SequenceBuilder.isPassthroughCompatible(project.clips, format: format)
    }
    private var canPassthrough: Bool {
        videoCanPassthrough && !project.hasVideoChanges && !project.hasAudioChanges
    }

    private var pictureSummary: String {
        var parts: [String] = []
        let clips = project.clips
        if clips.contains(where: { !$0.video.isNeutral }) { parts.append("clip picture adjusted") }
        let transitions = clips.indices.filter { TimelineLayout.transitionDuration(after: $0, in: clips) > 0 }.count
        if transitions > 0 { parts.append("\(transitions) transition\(transitions == 1 ? "" : "s")") }
        if clips.contains(where: { $0.changesSpeed }) { parts.append("speed changed") }
        let titles = project.titles.count
        if titles > 0 { parts.append("\(titles) title\(titles == 1 ? "" : "s")") }
        if project.captions.style.burnIn, !project.subtitles.isEmpty { parts.append("subtitles burnt in") }
        return parts.isEmpty ? "unchanged" : parts.joined(separator: ", ")
    }

    private var audioSummary: String {
        var parts: [String] = []
        if project.clips.contains(where: { !$0.audio.isNeutral }) { parts.append("clip levels adjusted") }
        if project.normalization.isEnabled {
            parts.append("normalized to \(Int(project.normalization.targetLUFS)) LUFS")
        }
        if let music = project.music { parts.append("music: \(music.name)") }
        return parts.isEmpty ? "unchanged" : parts.joined(separator: ", ")
    }

    var body: some View {
        @Bindable var project = project

        VStack(alignment: .leading, spacing: 16) {
            Text("Export Joined Video")
                .font(.title2.weight(.semibold))

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Clips:").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(project.clips.map(\.name).joined(separator: ", "))
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                GridRow {
                    Text("Duration:").foregroundStyle(.secondary)
                    Text(Timecode.string(for: project.totalDuration, fps: format.frameRate))
                        .monospacedDigit()
                }
                GridRow {
                    Text("Picture:").foregroundStyle(.secondary)
                    Text(pictureSummary).lineLimit(2)
                }
                GridRow {
                    Text("Audio:").foregroundStyle(.secondary)
                    Text(audioSummary).lineLimit(2)
                }
                GridRow {
                    Text("Size:").foregroundStyle(.secondary)
                    Picker("Size", selection: $project.outputSize) {
                        Text("Automatic – \(automatic.size.label) (largest clip)").tag(OutputSize?.none)
                        Divider()
                        ForEach(OutputFormat.sizeOptions(for: project.clips)) { option in
                            Text(option.label).tag(Optional(option.size))
                        }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Frame rate:").foregroundStyle(.secondary)
                    Picker("Frame rate", selection: $project.outputFrameRate) {
                        Text("Automatic – \(OutputFormat.frameRateLabel(automatic.frameRate)) fps (largest clip)")
                            .tag(Double?.none)
                        Divider()
                        ForEach(OutputFormat.frameRateOptions(for: project.clips)) { option in
                            Text(option.label).tag(Optional(option.frameRate))
                        }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("File type:").foregroundStyle(.secondary)
                    Picker("File type", selection: $container) {
                        ForEach(ExportContainer.allCases) { container in
                            Text(container.title).tag(container)
                                .selectionDisabled(!preset.supports(container))
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                if offersSubtitleTrack || !project.chapters.isEmpty {
                    GridRow(alignment: .top) {
                        Text("Include:").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            if offersSubtitleTrack {
                                Toggle("Subtitle track (\(project.subtitles.count), viewers switch it on and off)",
                                       isOn: $includesSubtitleTrack)
                            }
                            if !project.chapters.isEmpty {
                                Toggle("Chapters (\(project.chapters.count))", isOn: $includesChapters)
                            }
                        }
                    }
                }
                GridRow(alignment: .top) {
                    Text("Encoding:").foregroundStyle(.secondary)
                    Picker("Encoding", selection: $preset) {
                        ForEach(ExportPreset.allCases) { preset in
                            Text(preset.title)
                                .tag(preset)
                                .selectionDisabled(preset == .passthrough && !canPassthrough)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                }
            }
            .font(.callout)
            .disabled(exporter.isExporting)

            Text(encodingNote)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            status

            HStack {
                Spacer()
                if exporter.isExporting {
                    Button("Stop Export", role: .cancel) { exporter.cancel() }
                } else {
                    Button(isFinished ? "Done" : "Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Export…") { chooseDestinationAndExport() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(project.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(exporter.isExporting)
        .onAppear { preset = canPassthrough ? .passthrough : .h264 }
        .onChange(of: canPassthrough) { _, possible in
            if !possible, preset == .passthrough { preset = .h264 }
        }
        .onChange(of: preset) { _, preset in
            if !preset.supports(container) { container = .mov }
        }
    }

    private var encodingNote: String {
        if canPassthrough {
            return preset == .passthrough
                ? "All clips match the output format, so they are joined without re-encoding: fast and lossless."
                : "Clips are re-encoded. Choose original quality for a faster, lossless export."
        }
        let reason = if !clipsMatch {
            "The clips differ in codec, size, orientation or frame rate, so they are re-encoded."
        } else if !videoCanPassthrough {
            "The output format differs from the clips, so they are re-encoded."
        } else if project.hasVideoChanges {
            "The picture has been changed (picture settings, transitions, speed or titles), so the video is re-encoded."
        } else {
            "The audio has been changed (levels, fades, normalization or music), so the video is re-encoded too."
        }
        return reason + " Clips with a different aspect ratio are letterboxed."
    }

    private var isFinished: Bool {
        if case .finished = exporter.state { true } else { false }
    }

    @ViewBuilder
    private var status: some View {
        switch exporter.state {
        case .idle:
            EmptyView()
        case .exporting(let progress):
            ProgressView(value: progress) {
                Text("Exporting \(format.label)… \(Int(progress * 100))%")
            }
        case .finished(let url):
            HStack {
                Label("Exported “\(url.lastPathComponent)”", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        case .cancelled:
            Label("Export stopped.", systemImage: "xmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    private func chooseDestinationAndExport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [container.contentType]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "Joined.\(container.fileExtension)"
        panel.directoryURL = project.clips.first?.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exporter.start(project.snapshot, analyses: project.analyses, format: format, preset: preset,
                       container: container, extras: extras, to: url)
    }
}
