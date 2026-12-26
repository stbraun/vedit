import SwiftUI

/// Inspector section: stabilize a clip's or overlay's picture.
struct StabilizationSection: View {
    @Environment(EditorProject.self) private var project
    let video: VideoSettings
    /// Whether the clip can be stabilized (a movie, not a picture or freeze frame).
    let isMovie: Bool
    /// Whether the measured path still covers the used part.
    let covers: Bool
    let onAnalyze: () -> Void
    let onBegin: (String) -> Void
    let onChange: (String?, (inout VideoSettings) -> Void) -> Void

    var body: some View {
        Section("Stabilization") {
            if let stabilization = video.stabilization {
                InspectorSlider(title: "Smoothing", value: stabilization.strength, range: 0...1,
                                format: { String(format: "%.0f %%", $0 * 100) }, reset: 0.6,
                                onBegin: { _ in onBegin("Stabilization") },
                                onChange: { undoName, value in
                                    onChange(undoName.map { _ in "Stabilization" }) { video in
                                        video.stabilization?.strength = value
                                        video.stabilization?.updateZoom()
                                    }
                                })
                LabeledContent("Zoom") {
                    Text(String(format: "%.0f %%", (stabilization.zoom - 1) * 100))
                        .monospacedDigit()
                        .help("How far the picture is enlarged to hide the edges that the correction moves into view.")
                }
                if !covers {
                    Label("The clip now uses more than was measured.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    Button("Measure Again", action: onAnalyze)
                        .disabled(project.activity != nil)
                    Button("Remove") { onChange("Remove Stabilization") { $0.stabilization = nil } }
                }
            } else {
                Button("Stabilize", action: onAnalyze)
                    .disabled(!isMovie || project.activity != nil)
                Text("VEdit measures the camera movement once (this takes a moment), then smooths it and zooms in slightly to hide the edges.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Inspector row: make an overlay or title move with a subject in the video.
struct FollowControls: View {
    @Environment(EditorProject.self) private var project
    let target: EditorProject.FollowTarget
    let isFollowing: Bool

    var body: some View {
        HStack {
            Button(isFollowing ? "Pick Subject Again…" : "Follow Subject…") { project.requestFollow(target) }
                .disabled(project.activity != nil)
                .help("Draw a box around a subject in the preview; the item then moves along with it from the playhead on.")
            if isFollowing {
                Button("Stop Following") { project.stopFollowing(target) }
            }
        }
    }
}

/// Over the preview while a subject is picked: drag a box around it, then the tracking starts.
struct SubjectPickerView: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player
    let target: EditorProject.FollowTarget
    /// Aspect ratio (width / height) of the video shown.
    let aspect: Double

    @State private var start: CGPoint?
    @State private var current: CGPoint?

    var body: some View {
        GeometryReader { geometry in
            let frame = videoFrame(in: geometry.size)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.25)
                if let rect = selection(in: frame) {
                    Rectangle()
                        .strokeBorder(Color.yellow, style: StrokeStyle(lineWidth: 2, dash: [6, 3]))
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }
                VStack(spacing: 8) {
                    Text("Drag a box around the subject to follow")
                        .font(.headline)
                    Button("Cancel") { project.followRequest = nil }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { value in
                    start = value.startLocation
                    current = value.location
                }
                .onEnded { _ in
                    defer { start = nil; current = nil }
                    guard let rect = selection(in: frame), rect.width > 6, rect.height > 6 else { return }
                    let subject = CGRect(x: (rect.minX - frame.minX) / frame.width, y: (rect.minY - frame.minY) / frame.height,
                                         width: rect.width / frame.width, height: rect.height / frame.height)
                    let time = player.currentTime
                    Task { await project.follow(target, subject: subject, at: time) }
                })
        }
    }

    /// Where the video sits in the view (fitted, centred).
    private func videoFrame(in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return CGRect(origin: .zero, size: size) }
        let width = min(size.width, size.height * aspect), height = width / aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    private func selection(in frame: CGRect) -> CGRect? {
        guard let start, let current else { return nil }
        let rect = CGRect(x: min(start.x, current.x), y: min(start.y, current.y),
                          width: abs(current.x - start.x), height: abs(current.y - start.y))
        let clipped = rect.intersection(frame)
        return clipped.isNull ? nil : clipped
    }
}
