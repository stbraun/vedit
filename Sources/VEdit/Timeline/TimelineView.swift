import CoreMedia
import SwiftUI

/// Ruler, thumbnail strip and playhead. Click or drag to scrub; the slider zooms.
struct TimelineView: View {
    let clip: Clip
    @Environment(PlayerController.self) private var player

    @State private var thumbnails = ThumbnailGenerator()
    @State private var zoom: Double = 1
    @State private var visibleRect: CGRect = .zero
    @State private var scrollPosition = ScrollPosition(edge: .leading)

    private let rulerHeight: CGFloat = 22
    private let stripHeight: CGFloat = 64
    private let horizontalInset: CGFloat = 12

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            GeometryReader { geometry in
                timeline(viewportWidth: geometry.size.width)
            }
            .frame(height: rulerHeight + stripHeight + 12)
        }
        .background(.background.secondary)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Label(clip.name, systemImage: "film")
                .lineLimit(1)
                .truncationMode(.middle)
            Text("\(Int(clip.naturalSize.width))×\(Int(clip.naturalSize.height)) · \(formattedFPS) fps\(clip.hasAudio ? " · audio" : "")")
                .foregroundStyle(.secondary)
            Spacer()
            Image(systemName: "minus.magnifyingglass")
                .foregroundStyle(.secondary)
            Slider(value: $zoom, in: 1...40)
                .frame(width: 140)
                .controlSize(.small)
                .help("Zoom timeline")
            Image(systemName: "plus.magnifyingglass")
                .foregroundStyle(.secondary)
            Button("Fit") { zoom = 1 }
                .controlSize(.small)
                .disabled(zoom == 1)
        }
        .font(.callout)
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, 6)
    }

    private var formattedFPS: String {
        let fps = clip.frameRate
        return fps == fps.rounded() ? String(Int(fps)) : String(format: "%.2f", fps)
    }

    private func timeline(viewportWidth: CGFloat) -> some View {
        let duration = max(clip.duration.seconds, 0.001)
        let fitWidth = max(viewportWidth - 2 * horizontalInset, 1)
        let contentWidth = (fitWidth * zoom).rounded()
        let pixelsPerSecond = contentWidth / duration

        let tileWidth = max(stripHeight * clip.aspectRatio, 16)
        let tileCount = min(max(Int((contentWidth / tileWidth).rounded(.up)), 1), 400)
        let request = ThumbnailGenerator.Request(
            clipID: clip.id, count: tileCount, tileSize: CGSize(width: tileWidth, height: stripHeight))

        let playheadX = player.currentTime.seconds * pixelsPerSecond

        return ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    TimeRulerView(duration: duration, pixelsPerSecond: pixelsPerSecond)
                        .frame(width: contentWidth, height: rulerHeight)
                    thumbnailStrip(count: tileCount, tileWidth: tileWidth)
                        .frame(width: contentWidth, height: stripHeight, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                playhead
                    .offset(x: playheadX - 6)
            }
            .frame(width: contentWidth, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(scrubGesture(pixelsPerSecond: pixelsPerSecond))
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, 6)
        }
        .scrollIndicators(zoom > 1 ? .visible : .hidden)
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in
            visibleRect = rect
        }
        .onChange(of: player.currentTime) {
            followPlayhead(x: playheadX + horizontalInset)
        }
        .task(id: request) {
            // Debounce: resizing and zooming produce many requests in a row.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await thumbnails.generate(request, asset: clip.asset, duration: clip.duration)
        }
    }

    private func thumbnailStrip(count: Int, tileWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                Group {
                    if thumbnails.current?.count == count, let image = thumbnails.images[index] {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .frame(width: tileWidth, height: stripHeight)
                .clipped()
            }
        }
        .background(.black)
    }

    private var playhead: some View {
        VStack(spacing: 0) {
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: 10))
                .frame(width: 12, height: 10)
            Rectangle()
                .frame(width: 2)
        }
        .foregroundStyle(.red)
        .frame(width: 12, height: rulerHeight + stripHeight)
        .allowsHitTesting(false)
    }

    private func scrubGesture(pixelsPerSecond: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if player.isPlaying { player.pause() }
                player.seek(toSeconds: value.location.x / pixelsPerSecond)
            }
    }

    /// Keeps the playhead in view while playing when the timeline is zoomed in.
    private func followPlayhead(x: Double) {
        guard zoom > 1, player.isPlaying, visibleRect.width > 0 else { return }
        if x > visibleRect.maxX - 24 || x < visibleRect.minX {
            scrollPosition.scrollTo(x: max(x - 24, 0))
        }
    }
}
