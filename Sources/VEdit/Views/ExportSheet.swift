import AppKit
import SwiftUI

/// Joins all clips and writes them to one .mov file.
struct ExportSheet: View {
    @Environment(EditorProject.self) private var project
    @Environment(\.dismiss) private var dismiss
    @State private var exporter = Exporter()
    @State private var preset: ExportPreset = .h264

    private var canPassthrough: Bool { SequenceBuilder.isPassthroughCompatible(project.clips) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export Joined Video")
                .font(.title2.weight(.semibold))

            summary

            Picker("Format:", selection: $preset) {
                ForEach(ExportPreset.allCases) { preset in
                    Text(preset.title)
                        .tag(preset)
                        .selectionDisabled(preset == .passthrough && !canPassthrough)
                }
            }
            .pickerStyle(.radioGroup)
            .disabled(exporter.isExporting)

            Text(formatNote)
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
        .frame(width: 480)
        .interactiveDismissDisabled(exporter.isExporting)
        .onAppear { preset = canPassthrough ? .passthrough : .h264 }
    }

    private var summary: some View {
        let first = project.clips.first
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                Text("Clips:").foregroundStyle(.secondary)
                Text(project.clips.map(\.name).joined(separator: ", "))
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            GridRow {
                Text("Duration:").foregroundStyle(.secondary)
                Text(Timecode.string(for: project.totalDuration, fps: first?.frameRate ?? 30))
                    .monospacedDigit()
            }
            if let first {
                GridRow {
                    Text("Output:").foregroundStyle(.secondary)
                    let size = SequenceBuilder.outputSize(for: project.clips)
                    Text("\(Int(size.width))×\(Int(size.height)) (largest clip), \(String(format: "%g", first.frameRate)) fps (first clip)")
                }
            }
        }
        .font(.callout)
    }

    private var formatNote: String {
        if canPassthrough {
            return preset == .passthrough
                ? "All clips share the same format, so they are joined without re-encoding: fast and lossless."
                : "Clips are re-encoded. Choose original quality for a faster, lossless export."
        }
        return "The clips differ in codec, size or orientation, so they are re-encoded. "
            + "Clips with a different aspect ratio are letterboxed."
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
                Text("Exporting… \(Int(progress * 100))%")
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
        panel.allowedContentTypes = Clip.supportedTypes
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "Joined.mov"
        panel.directoryURL = project.clips.first?.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exporter.start(clips: project.clips, preset: preset, to: url)
    }
}
