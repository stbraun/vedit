import CoreMedia
import SwiftUI

/// One clip on the timeline track: thumbnails and audio waveform of its used range, its name,
/// a selection border, and trim handles on both edges.
///
/// Thumbnails cover the whole source file and are shifted and clipped to the used range, so
/// trimming only changes what is visible and doesn't regenerate them.
struct ClipStripView: View {
    let clip: Clip
    /// The used part of the source to show (the proposed range while a trim is being dragged).
    let range: CMTimeRange
    let pixelsPerSecond: Double
    let height: CGFloat
    let waveformHeight: CGFloat
    let audio: AudioState
    let isSelected: Bool
    let isTrimming: Bool
    var onTrimChanged: (EditorProject.TrimEdge, CGFloat) -> Void = { _, _ in }
    var onTrimEnded: (EditorProject.TrimEdge) -> Void = { _ in }
    /// A volume keyframe dragged up or down: its index, the new gain, and whether the drag began.
    var onVolumeKeyframe: (Int, Double, Bool) -> Void = { _, _, _ in }

    /// What the waveform row shows.
    enum AudioState {
        case none
        case analyzing
        case ready(AudioAnalysis, gainDB: Double?)
    }

    @State private var thumbnails = ThumbnailGenerator()
    @State private var isHovering = false
    /// The volume keyframe being dragged and its gain when the drag began.
    @State private var volumeDrag: (index: Int, startGain: Double)?

    private let handleWidth: CGFloat = 10
    /// Pixels per second of *source* time (the clip's speed stretches or squeezes it).
    private var sourceScale: Double { pixelsPerSecond / clip.rate }

    var body: some View {
        let width = max(range.duration.seconds * sourceScale, 2)
        let tileWidth = max(height * clip.aspectRatio, 16)
        let single = clip.showsSinglePicture
        // A still or freeze frame shows one picture, repeated; a movie's thumbnails cover the whole source.
        let fullWidth = single ? width : max(clip.duration.seconds * sourceScale, 1)
        let count = single ? 1 : min(max(Int((fullWidth / tileWidth).rounded(.up)), 1), 300)
        let stride = single ? tileWidth : fullWidth / Double(count)
        let request = ThumbnailGenerator.Request(
            media: clip.asset.url, count: count, tileWidth: stride, tileHeight: height,
            rangeStart: clip.isFreezeFrame ? range.start.seconds : 0,
            rangeDuration: clip.isFreezeFrame ? 0.02 : clip.isStill ? 0.1 : clip.duration.seconds)

        VStack(spacing: 0) {
            Group {
                if single {
                    stillRow(width: width, tileWidth: tileWidth, request: request)
                } else {
                    thumbnailRow(count: count, stride: stride, fullWidth: fullWidth, request: request)
                }
            }
            .frame(width: width, height: height, alignment: .leading)
            .clipped()
            .overlay(alignment: .bottomLeading) { pictureKeyframes(width: width) }
            waveformRow(width: width)
                .frame(width: width, height: waveformHeight)
                .overlay(alignment: .topLeading) { volumeLine(width: width) }
        }
        .background(.black)
        .overlay(alignment: .topLeading) { nameLabel(width: width) }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(isSelected ? Color.accentColor : Color.white.opacity(0.3),
                              lineWidth: isSelected ? 3 : 1)
        }
        .overlay(alignment: .leading) { if canTrim(width) { handle(.start) } }
        .overlay(alignment: .trailing) { if canTrim(width) { handle(.end) } }
        .onHover { isHovering = $0 }
        .task(id: request) {
            // Debounce: resizing and zooming produce many requests in a row.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await thumbnails.generate(request, asset: clip.asset)
        }
    }

    /// Freeze frames have no handles: their length is set in the inspector.
    private func canTrim(_ width: CGFloat) -> Bool { !clip.isFreezeFrame && width >= 3 * handleWidth }

    private func thumbnailRow(count: Int, stride: Double, fullWidth: Double,
                              request: ThumbnailGenerator.Request) -> some View {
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
        .offset(x: -range.start.seconds * sourceScale)
    }

    private func stillRow(width: CGFloat, tileWidth: CGFloat, request: ThumbnailGenerator.Request) -> some View {
        let tiles = max(Int((width / tileWidth).rounded(.up)), 1)
        return HStack(spacing: 0) {
            ForEach(0..<tiles, id: \.self) { _ in
                Group {
                    if thumbnails.current == request, let image = thumbnails.images[0] {
                        Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .frame(width: tileWidth, height: height)
                .clipped()
            }
        }
    }

    @ViewBuilder
    private func waveformRow(width: CGFloat) -> some View {
        ZStack {
            Color(white: 0.12)
            switch audio {
            case .none:
                if width > 60 {
                    Group {
                        if clip.isFreezeFrame {
                            Label("freeze frame", systemImage: "pause.rectangle")
                        } else if clip.isStill {
                            Label("image", systemImage: "photo")
                        } else if clip.isReversed, clip.hasAudio {
                            Label("no sound backwards", systemImage: "speaker.slash")
                        } else {
                            Text("no audio")
                        }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                }
            case .analyzing:
                if width > 60 { Text("analyzing…").font(.caption2).foregroundStyle(.secondary) }
            case .ready(let analysis, let gainDB):
                let speed = clip.speed
                let ramped = clip.speedRamp != nil
                let duration = ramped ? clip.timelineDuration.seconds : range.duration.seconds / speed
                let start = range.start.seconds
                let gain = Double(AudioLevels.linear(gainDB))
                let settings = clip.audio
                let mapping = clip
                WaveformView(
                    analysis: analysis, pixelsPerSecond: pixelsPerSecond,
                    // Under a speed ramp, the source time follows the ramp.
                    sourceTime: { ramped ? start + mapping.sourceOffset(atTimelineOffset: $0) : start + $0 * speed },
                    level: { t in
                        let keyframes = settings.volumeKeyframes == nil ? 1
                            : Double(AudioLevels.linear(settings.keyframeGainDB(
                                at: ramped ? start + mapping.sourceOffset(atTimelineOffset: t) : start + t * speed)))
                        return gain * AudioLevels.fadeEnvelope(at: t, duration: duration, settings: settings) * keyframes
                    })
                if gainDB == nil, width > 60 {
                    Image(systemName: "speaker.slash.fill").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Picture keyframes as diamonds along the bottom of the thumbnails.
    @ViewBuilder
    private func pictureKeyframes(width: CGFloat) -> some View {
        if let frames = clip.video.animation?.keyframes, !frames.isEmpty {
            ZStack(alignment: .bottomLeading) {
                ForEach(Array(frames.enumerated()), id: \.offset) { _, frame in
                    let played = clip.isReversed ? clip.duration.seconds - frame.time : frame.time
                    let x = clip.timelineOffset(atSourceOffset: played - range.start.seconds) * pixelsPerSecond
                    if x >= -4, x <= width + 4 {
                        Image(systemName: "diamond.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.yellow)
                            .shadow(radius: 1)
                            .offset(x: x - 4, y: -2)
                    }
                }
            }
            .frame(width: width, alignment: .bottomLeading)
            .allowsHitTesting(false)
        }
    }

    /// The volume keyframes as a yellow line with points that can be dragged up or down.
    @ViewBuilder
    private func volumeLine(width: CGFloat) -> some View {
        if clip.playsAudio, let frames = clip.audio.volumeKeyframes, !frames.isEmpty {
            let range = VolumeKeyframe.range
            let y = { (gain: Double) in self.waveformHeight * (1 - (gain - range.lowerBound) / (range.upperBound - range.lowerBound)) }
            let points = frames.map { frame in
                CGPoint(x: clip.timelineOffset(atSourceOffset: frame.time - self.range.start.seconds) * pixelsPerSecond,
                        y: y(frame.gainDB))
            }
            ZStack(alignment: .topLeading) {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: points[0].y))
                    for point in points { path.addLine(to: point) }
                    path.addLine(to: CGPoint(x: width, y: points[points.count - 1].y))
                }
                .stroke(Color.yellow.opacity(0.9), lineWidth: 1.5)
                .allowsHitTesting(false)
                ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                    Circle()
                        .fill(Color.yellow)
                        .frame(width: 9, height: 9)
                        .contentShape(Rectangle().inset(by: -4))
                        .offset(x: point.x - 4.5, y: point.y - 4.5)
                        .highPriorityGesture(DragGesture(minimumDistance: 1)
                            .onChanged { value in
                                let began = volumeDrag == nil
                                if began { volumeDrag = (index, frames[index].gainDB) }
                                guard let drag = volumeDrag else { return }
                                let gain = drag.startGain
                                    - Double(value.translation.height) / Double(waveformHeight) * (range.upperBound - range.lowerBound)
                                onVolumeKeyframe(drag.index, (gain * 2).rounded() / 2, began)
                            }
                            .onEnded { _ in volumeDrag = nil })
                        .help(String(format: "Volume keyframe: %+.1f dB. Drag up or down.", frames[index].gainDB))
                }
            }
            .frame(width: width, height: waveformHeight, alignment: .topLeading)
            .clipped()
        }
    }

    @ViewBuilder
    private func nameLabel(width: CGFloat) -> some View {
        if width > 48 {
            HStack(spacing: 3) {
                if clip.isTrimmed || isTrimming {
                    Image(systemName: "scissors")
                }
                if clip.isFreezeFrame {
                    Image(systemName: "pause.rectangle")
                }
                if clip.isReversed {
                    Image(systemName: "backward.fill").foregroundStyle(.yellow)
                }
                if clip.video.motion != nil {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                if !clip.video.isNeutral {
                    Image(systemName: "camera.filters")
                }
                if clip.speedRamp != nil, !clip.isFreezeFrame {
                    Image(systemName: "speedometer").foregroundStyle(.yellow)
                } else if clip.speed != 1, !clip.isFreezeFrame {
                    Text(Speed.label(clip.speed)).foregroundStyle(.yellow)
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
        .frame(width: handleWidth, height: height + waveformHeight)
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
