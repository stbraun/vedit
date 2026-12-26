import CoreMedia
import SwiftUI

/// One clip on the timeline track: thumbnails of its used range, its name, a selection border,
/// and trim handles on both edges.
///
/// Thumbnails cover the whole source file and are shifted and clipped to the used range, so
/// trimming only changes what is visible and doesn't regenerate them.
struct ClipStripView: View {
    let clip: Clip
    /// The used part of the source to show (the proposed range while a trim is being dragged).
    let range: CMTimeRange
    let pixelsPerSecond: Double
    let height: CGFloat
    let isSelected: Bool
    let isTrimming: Bool
    var onTrimChanged: (EditorProject.TrimEdge, CGFloat) -> Void = { _, _ in }
    var onTrimEnded: (EditorProject.TrimEdge) -> Void = { _ in }

    @State private var thumbnails = ThumbnailGenerator()
    @State private var isHovering = false

    private let handleWidth: CGFloat = 10

    var body: some View {
        let width = max(range.duration.seconds * pixelsPerSecond, 2)
        let fullWidth = max(clip.duration.seconds * pixelsPerSecond, 1)
        let tileWidth = max(height * clip.aspectRatio, 16)
        let count = min(max(Int((fullWidth / tileWidth).rounded(.up)), 1), 300)
        let stride = fullWidth / Double(count)
        let request = ThumbnailGenerator.Request(
            count: count, tileWidth: stride, tileHeight: height,
            rangeStart: 0, rangeDuration: clip.duration.seconds)

        HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                Group {
                    if thumbnails.current == request, let image = thumbnails.images[index] {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .frame(width: stride, height: height)
                .clipped()
            }
        }
        .frame(width: fullWidth, height: height, alignment: .leading)
        .offset(x: -range.start.seconds * pixelsPerSecond)
        .frame(width: width, height: height, alignment: .leading)
        .clipped()
        .background(.black)
        .overlay(alignment: .topLeading) { nameLabel(width: width) }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(isSelected ? Color.accentColor : Color.white.opacity(0.3),
                              lineWidth: isSelected ? 3 : 1)
        }
        .overlay(alignment: .leading) { if width >= 3 * handleWidth { handle(.start) } }
        .overlay(alignment: .trailing) { if width >= 3 * handleWidth { handle(.end) } }
        .onHover { isHovering = $0 }
        .task(id: request) {
            // Debounce: resizing and zooming produce many requests in a row.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await thumbnails.generate(request, asset: clip.asset)
        }
    }

    @ViewBuilder
    private func nameLabel(width: CGFloat) -> some View {
        if width > 48 {
            HStack(spacing: 3) {
                if clip.isTrimmed || isTrimming {
                    Image(systemName: "scissors")
                }
                Text(clip.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
            .padding(.leading, handleWidth)
            .padding(4)
            .frame(maxWidth: width, alignment: .leading)
        }
    }

    private func handle(_ edge: EditorProject.TrimEdge) -> some View {
        let visible = isSelected || isHovering || isTrimming
        return ZStack {
            if visible {
                UnevenRoundedRectangle(
                    topLeadingRadius: edge == .start ? 4 : 0, bottomLeadingRadius: edge == .start ? 4 : 0,
                    bottomTrailingRadius: edge == .end ? 4 : 0, topTrailingRadius: edge == .end ? 4 : 0)
                    .fill(.yellow)
                Image(systemName: edge == .start ? "chevron.compact.left" : "chevron.compact.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.black.opacity(0.7))
            }
        }
        .frame(width: handleWidth, height: height)
        .contentShape(Rectangle())
        .pointerStyle(.frameResize(position: edge == .start ? .leading : .trailing))
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { onTrimChanged(edge, $0.translation.width) }
                .onEnded { _ in onTrimEnded(edge) }
        )
        .help(edge == .start ? "Drag to trim the start of the clip" : "Drag to trim the end of the clip")
    }
}
