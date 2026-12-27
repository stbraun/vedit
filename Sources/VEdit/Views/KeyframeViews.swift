import CoreMedia
import SwiftUI

/// Where the playhead is in a clip's media, and how media times map back to the timeline.
@MainActor
struct ClipPlayhead {
    let clip: Clip
    let segment: EditorProject.Segment
    /// Media seconds at the playhead, or nil when the playhead isn't on the clip.
    let mediaTime: Double?

    init?(_ clip: Clip, project: EditorProject, time: Double) {
        guard let segment = project.segments.first(where: { $0.id == clip.id }) else { return nil }
        self.clip = clip
        self.segment = segment
        let inside = time >= segment.start.seconds - 1e-6 && time <= segment.end.seconds + 1e-6
        mediaTime = inside ? clip.sourceClock(timelineStart: segment.start.seconds).mediaTime(at: time) : nil
    }

    /// Keyframes this close (media seconds) count as being at the playhead: about a frame.
    var tolerance: Double { max(clip.frameDuration.seconds, 1 / 60) * max(clip.rate, 1) * 0.75 }

    /// Timeline seconds where media time `time` is shown.
    func timelineTime(ofMedia time: Double) -> Double {
        let played = clip.isReversed ? clip.duration.seconds - time : time
        return segment.start.seconds + clip.timelineOffset(atSourceOffset: played - clip.sourceRange.start.seconds)
    }
}

/// Inspector section: colour and framing keyframes of a clip.
struct PictureKeyframesSection: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player
    let clip: Clip

    var body: some View {
        let playhead = ClipPlayhead(clip, project: project, time: player.currentTime.seconds)
        let time = playhead?.mediaTime
        Section("Keyframes") {
            if let animation = clip.video.animation, let playhead {
                ForEach(Array(animation.keyframes.enumerated()), id: \.offset) { index, keyframe in
                    let at = time.map { abs($0 - keyframe.time) <= playhead.tolerance } ?? false
                    HStack {
                        Image(systemName: "diamond.fill").foregroundStyle(at ? Color.yellow : Color.secondary)
                        Button(Timecode.rulerLabel(seconds: playhead.timelineTime(ofMedia: keyframe.time), showTenths: true)) {
                            player.seek(toSeconds: playhead.timelineTime(ofMedia: keyframe.time))
                        }
                        .buttonStyle(.link)
                        Spacer()
                        Button {
                            project.updateVideo(of: clip.id, undoName: "Remove Keyframe") { video in
                                video.animation?.remove(at: index)
                                if video.animation?.keyframes.isEmpty == true { video.animation = nil }
                            }
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                    }
                }
                if let time {
                    framingSliders(animation.values(at: time).framing, time: time, tolerance: playhead.tolerance)
                }
                Text("With keyframes, Color Correction and these sliders change the picture at the playhead, adding a keyframe there if needed. The picture changes smoothly between keyframes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Add Keyframe at Playhead") { addKeyframe(at: time) }
                    .disabled(time == nil)
                if clip.video.animation != nil {
                    Button("Remove All") {
                        project.updateVideo(of: clip.id, undoName: "Remove Keyframes") { video in
                            if let time, let animation = video.animation { video.color = animation.values(at: time).color }
                            video.animation = nil
                        }
                    }
                }
            }
            if clip.video.animation == nil {
                Text("Keyframes animate exposure, colour and zoom over the clip.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func addKeyframe(at time: Double?) {
        guard let time else { return }
        let playhead = ClipPlayhead(clip, project: project, time: player.currentTime.seconds)
        project.updateVideo(of: clip.id, undoName: "Add Keyframe") { video in
            if var animation = video.animation {
                animation.update(at: time, tolerance: playhead?.tolerance ?? 0.01) { _ in }
                video.animation = animation
            } else {
                // Start from what is shown now: the colour correction and the pan & zoom framing.
                let progress = playhead.map { p in
                    p.segment.duration.seconds > 0
                        ? (player.currentTime.seconds - p.segment.start.seconds) / p.segment.duration.seconds : 0
                } ?? 0
                let framing = video.motion?.framing(at: progress) ?? Motion.Framing()
                video.animation = PictureAnimation([PictureKeyframe(time: time, color: video.color, framing: framing)])
                video.motion = nil
            }
        }
    }

    @ViewBuilder
    private func framingSliders(_ framing: Motion.Framing, time: Double, tolerance: Double) -> some View {
        let percent = { (value: Double) in String(format: "%.0f %%", value * 100) }
        slider("Zoom", framing.zoom, Motion.zoomRange, percent, reset: 1, time: time, tolerance: tolerance) { $0.zoom = $1 }
        slider("Horizontal", framing.centerX, 0...1, percent, reset: 0.5, time: time, tolerance: tolerance) { $0.centerX = $1 }
            .disabled(framing.zoom <= 1.001)
        slider("Vertical", framing.centerY, 0...1, percent, reset: 0.5, time: time, tolerance: tolerance) { $0.centerY = $1 }
            .disabled(framing.zoom <= 1.001)
    }

    private func slider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ format: @escaping (Double) -> String,
                        reset: Double, time: Double, tolerance: Double,
                        apply: @escaping (inout Motion.Framing, Double) -> Void) -> some View {
        InspectorSlider(title: title, value: value, range: range, format: format, reset: reset,
                        onBegin: { project.registerUndo($0) },
                        onChange: { name, new in
                            project.updateVideo(of: clip.id, undoName: name) { video in
                                video.animation?.update(at: time, tolerance: tolerance) { keyframe in
                                    apply(&keyframe.framing, new)
                                    keyframe.framing = keyframe.framing.clamped
                                }
                            }
                        })
    }
}

/// Inspector section: the volume line of a clip or voice-over (keyframes in media time).
struct VolumeKeyframesSection: View {
    @Environment(PlayerController.self) private var player
    let settings: AudioSettings
    /// Media seconds at the playhead (nil when it isn't on the item), and its tolerance.
    let playheadMedia: Double?
    let tolerance: Double
    /// Timeline seconds of a media time, for jumping to a keyframe.
    let timelineTime: (Double) -> Double
    let onBegin: (String) -> Void
    let onChange: (String?, (inout AudioSettings) -> Void) -> Void

    var body: some View {
        Section("Volume Keyframes") {
            ForEach(Array((settings.volumeKeyframes ?? []).enumerated()), id: \.offset) { index, keyframe in
                let at = playheadMedia.map { abs($0 - keyframe.time) <= tolerance } ?? false
                HStack {
                    Image(systemName: "diamond.fill").foregroundStyle(at ? Color.yellow : Color.secondary)
                    Button(Timecode.rulerLabel(seconds: timelineTime(keyframe.time), showTenths: true)) {
                        player.seek(toSeconds: timelineTime(keyframe.time))
                    }
                    .buttonStyle(.link)
                    .frame(width: 54, alignment: .leading)
                    Slider(value: Binding(get: { keyframe.gainDB },
                                          set: { gain in onChange(nil) { $0.volumeKeyframes?[index].gainDB = gain } }),
                           in: VolumeKeyframe.range) { editing in
                        if editing { onBegin("Volume Keyframe") }
                    }
                    NumericValue(title: "Volume", value: keyframe.gainDB, range: VolumeKeyframe.range,
                                 format: { String(format: "%+.1f dB", $0) }, reset: 0) { gain in
                        onChange("Volume Keyframe") { audio in
                            guard audio.volumeKeyframes?.indices.contains(index) == true else { return }
                            audio.volumeKeyframes?[index].gainDB = gain
                        }
                    }
                    Button {
                        onChange("Remove Volume Keyframe") { $0.removeVolumeKeyframe(at: index) }
                    } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                }
            }
            HStack {
                Button("Add Keyframe at Playhead") {
                    guard let time = playheadMedia else { return }
                    onChange("Add Volume Keyframe") { audio in
                        audio.setVolumeKeyframe(at: time, gainDB: audio.keyframeGainDB(at: time), tolerance: tolerance)
                    }
                }
                .disabled(playheadMedia == nil)
                if settings.volumeKeyframes != nil {
                    Button("Remove All") { onChange("Remove Volume Keyframes") { $0.volumeKeyframes = nil } }
                }
            }
            Text("Keyframes raise or lower the volume at moments of the clip, on top of its volume; it changes gradually between them. Drag the points on the clip's waveform up or down too.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
