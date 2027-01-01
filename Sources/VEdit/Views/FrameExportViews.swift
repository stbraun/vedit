import AppKit
import CoreMedia
import SwiftUI

/// File > Export Current Frame…: saves the picture at the playhead as an image.
@MainActor
enum CurrentFrameExport {
    static func run(project: EditorProject, time: CMTime) {
        guard !project.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = FrameExporter.imageTypes
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let stamp = Timecode.string(for: time, fps: project.outputFormat.frameRate).replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = "\(project.displayName) \(stamp).png"
        panel.message = "The file type follows the extension: .png, .jpg, .heic or .tiff."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let snapshot = project.snapshot, format = project.outputFormat
        Task {
            do {
                let image = try await FrameExporter.image(of: snapshot, format: format, at: time)
                try FrameExporter.write(image, to: url, protecting: snapshot.mediaURLs)
            } catch {
                project.errorMessage = "“\(url.lastPathComponent)”: \(error.localizedDescription)"
            }
        }
    }
}

/// File > Export Animated GIF…: part of the timeline as a small looping animation.
struct GIFExportSheet: View {
    @Environment(EditorProject.self) private var project
    @Environment(\.dismiss) private var dismiss
    @State private var exporter = GIFExporter()
    @AppStorage("gifWidth") private var width = 480
    @AppStorage("gifFrameRate") private var frameRate = 15.0
    @AppStorage("gifLoops") private var loops = true
    @State private var useMarkedRange = true

    private var range: CMTimeRange {
        if useMarkedRange, let marked = project.markedRange { return marked }
        return CMTimeRange(start: .zero, duration: project.totalDuration)
    }

    private var options: GIFOptions { GIFOptions(range: range, width: width, frameRate: frameRate, loops: loops) }

    var body: some View {
        let size = options.size(for: project.outputFormat.size)
        VStack(alignment: .leading, spacing: 16) {
            Text("Export Animated GIF").font(.title2.weight(.semibold))
            Form {
                Picker("Part", selection: $useMarkedRange) {
                    Text("Marked range").tag(true)
                    Text("Whole video").tag(false)
                }
                .disabled(project.markedRange == nil)
                Picker("Width", selection: $width) {
                    ForEach(GIFOptions.widths, id: \.self) { Text("\($0) pixels").tag($0) }
                }
                Picker("Frame rate", selection: $frameRate) {
                    ForEach(GIFOptions.frameRates, id: \.self) { Text("\(Int($0)) fps").tag($0) }
                }
                Toggle("Loop forever", isOn: $loops)
                LabeledContent("Result") {
                    Text("\(Int(size.width))×\(Int(size.height)), \(options.times.count) frames, "
                         + Timecode.string(for: range.duration, fps: frameRate))
                        .monospacedDigit()
                }
            }
            .disabled(exporter.isExporting)
            if range.duration.seconds > 30 {
                Text("GIFs of more than a few seconds get very large; mark a shorter part (I and O) if you can.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
        .frame(width: 460)
        .interactiveDismissDisabled(exporter.isExporting)
        .onAppear { useMarkedRange = project.markedRange != nil }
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
            ProgressView(value: progress) { Text("Writing GIF… \(Int(progress * 100))%") }
        case .finished(let url):
            HStack {
                Label("Exported “\(url.lastPathComponent)”", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .cancelled:
            Label("Export stopped.", systemImage: "xmark.circle").foregroundStyle(.secondary)
        }
    }

    private func chooseDestinationAndExport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.gif]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(project.displayName).gif"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exporter.start(project.snapshot, format: project.outputFormat, options: options, to: url)
    }
}
