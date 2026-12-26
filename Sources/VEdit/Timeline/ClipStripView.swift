import SwiftUI

/// One clip on the timeline track: thumbnails of its used range, its name, and a selection border.
struct ClipStripView: View {
    let clip: Clip
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool

    @State private var thumbnails = ThumbnailGenerator()

    var body: some View {
        let tileWidth = max(height * clip.aspectRatio, 16)
        let count = min(max(Int((width / tileWidth).rounded(.up)), 1), 300)
        let request = ThumbnailGenerator.Request(
            count: count, tileWidth: tileWidth, tileHeight: height,
            rangeStart: clip.sourceRange.start.seconds, rangeDuration: clip.sourceRange.duration.seconds)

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
                .frame(width: tileWidth, height: height)
                .clipped()
            }
        }
        .frame(width: width, height: height, alignment: .leading)
        .clipped()
        .background(.black)
        .overlay(alignment: .topLeading) {
            if width > 48 {
                Text(clip.name)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                    .padding(4)
                    .frame(maxWidth: width, alignment: .leading)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(isSelected ? Color.accentColor : Color.white.opacity(0.3),
                              lineWidth: isSelected ? 3 : 1)
        }
        .task(id: request) {
            // Debounce: resizing and zooming produce many requests in a row.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await thumbnails.generate(request, asset: clip.asset)
        }
    }
}
