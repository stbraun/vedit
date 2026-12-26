import AVFoundation

/// Stabilization and tracking: the analysis runs in the background with a progress bar, then the
/// result is stored as one undoable change.
extension EditorProject {
    /// What a subject picked in the preview is tracked for.
    enum FollowTarget: Equatable {
        case overlay(Overlay.ID)
        case title(TitleOverlay.ID)
    }

    /// Seconds between samples of a measured path.
    private static func sampleInterval(_ frameRate: Double) -> Double { 1 / min(max(frameRate, 10), 60) }

    private func reportProgress(_ fraction: Double) {
        guard activity != nil else { return }
        activity?.progress = fraction
    }

    private func progressHandler() -> @Sendable (Double) -> Void {
        { fraction in Task { @MainActor [weak self] in self?.reportProgress(fraction) } }
    }

    // MARK: Stabilization

    /// Measures the camera movement over the clip's used part (plus a second either side, for
    /// smoothing) and turns stabilization on.
    func stabilize(_ id: Clip.ID, strength: Double = 0.6) async {
        guard let clip = clips.first(where: { $0.id == id }), !clip.showsSinglePicture else { return }
        guard let path = await measureCamera(of: clip) else { return }
        updateVideo(of: id, undoName: "Stabilize") { video in
            video.stabilization = Stabilization(strength: video.stabilization?.strength ?? strength, x: path.x, y: path.y)
        }
    }

    func stabilizeOverlay(_ id: Overlay.ID, strength: Double = 0.6) async {
        guard let overlay = overlays.first(where: { $0.id == id }), !overlay.clip.showsSinglePicture else { return }
        guard let path = await measureCamera(of: overlay.clip) else { return }
        updateOverlay(id, undoName: "Stabilize") { overlay in
            let current = overlay.clip.video.stabilization?.strength ?? strength
            overlay.clip.video.stabilization = Stabilization(strength: current, x: path.x, y: path.y)
        }
    }

    /// Whether the measured path covers the clip's used part (trimming wider needs a new analysis).
    static func stabilizationCovers(_ clip: Clip) -> Bool {
        guard let stabilization = clip.video.stabilization else { return true }
        let range = clip.mediaRange
        return stabilization.x.start <= range.lowerBound + 0.05 && stabilization.x.end >= range.upperBound - 0.1
    }

    private func measureCamera(of clip: Clip) async -> (x: SampledPath, y: SampledPath)? {
        activity = Activity(message: "Measuring camera movement in “\(clip.name)”…", progress: 0)
        defer { activity = nil }
        let range = clip.mediaRange
        let start = max(range.lowerBound - 1, 0), end = min(range.upperBound + 1, clip.duration.seconds)
        do {
            let source = try await MotionAnalysis.FrameSource.media(
                clip.sourceAsset, transform: clip.preferredTransform,
                range: CMTimeRange(start: Timecode.time(seconds: start), end: Timecode.time(seconds: end)))
            return try await MotionAnalysis.measureCameraPath(source, interval: Self.sampleInterval(clip.frameRate),
                                                              progress: progressHandler())
        } catch is CancellationError {
            return nil
        } catch {
            errorMessage = "“\(clip.name)”: \(error.localizedDescription)"
            return nil
        }
    }

    // MARK: Tracked blur regions

    /// Makes a blur region of clip `id` follow what it covers at `time` (timeline time), from
    /// there to the end of the clip.
    func trackBlurRegion(_ regionID: PrivacyBlur.Region.ID, inClip id: Clip.ID, at time: CMTime) async {
        guard let clip = clips.first(where: { $0.id == id }), !clip.showsSinglePicture,
              let region = clip.video.privacyBlur?.regions.first(where: { $0.id == regionID }),
              let segment = segments.first(where: { $0.id == id }) else { return }
        let clock = clip.sourceClock(timelineStart: segment.start.seconds)
        let from = clock.mediaTime(at: min(max(time, segment.start), segment.end).seconds)
        let end = clip.isReversed ? clip.mediaRange.lowerBound : clip.mediaRange.upperBound
        guard let rect = Self.uncropped(region, clip.video), abs(end - from) > 0.1 else {
            errorMessage = "Tracking needs a clip that isn't rotated or flipped, and some of it after the playhead."
            return
        }
        guard let track = await track(clip, from: rect, mediaTimes: min(from, end)...max(from, end),
                                      backwards: clip.isReversed) else { return }
        updateVideo(of: id, undoName: "Track Region") { video in
            guard let index = video.privacyBlur?.regions.firstIndex(where: { $0.id == regionID }) else { return }
            video.privacyBlur?.regions[index].track = track
        }
    }

    func stopTracking(_ regionID: PrivacyBlur.Region.ID, inClip id: Clip.ID) {
        updateVideo(of: id, undoName: "Stop Tracking") { video in
            guard let index = video.privacyBlur?.regions.firstIndex(where: { $0.id == regionID }) else { return }
            video.privacyBlur?.regions[index].track = nil
        }
    }

    /// A region of the cropped picture in the uncropped one (nil when the clip is rotated or flipped,
    /// which tracking doesn't support).
    static func uncropped(_ region: PrivacyBlur.Region, _ video: VideoSettings) -> CGRect? {
        guard video.rotation == .none, !video.flipHorizontal, !video.flipVertical else { return nil }
        let crop = video.crop
        let width = 1 - crop.left - crop.right, height = 1 - crop.top - crop.bottom
        return CGRect(x: crop.left + region.x * width, y: crop.top + region.y * height,
                      width: region.width * width, height: region.height * height)
    }

    private func track(_ clip: Clip, from rect: CGRect, mediaTimes: ClosedRange<Double>, backwards: Bool) async -> TrackPath? {
        activity = Activity(message: "Tracking in “\(clip.name)”…", progress: 0)
        defer { activity = nil }
        do {
            // A reversed clip plays the media backwards: track in its reversed copy instead.
            let asset = backwards ? clip.asset : clip.sourceAsset
            let duration = clip.duration.seconds
            let range = backwards ? (duration - mediaTimes.upperBound)...(duration - mediaTimes.lowerBound) : mediaTimes
            let source = try await MotionAnalysis.FrameSource.media(
                asset, transform: clip.preferredTransform,
                range: CMTimeRange(start: Timecode.time(seconds: range.lowerBound), end: Timecode.time(seconds: range.upperBound)))
            var track = try await MotionAnalysis.track(source, from: rect, interval: Self.sampleInterval(clip.frameRate),
                                                       progress: progressHandler())
            if backwards { track = track.reversed(duration: duration) }
            return track
        } catch is CancellationError {
            return nil
        } catch {
            errorMessage = "“\(clip.name)”: \(error.localizedDescription)"
            return nil
        }
    }

    // MARK: Following a subject

    /// Asks for a subject to be picked in the preview; `follow(_:subject:at:)` gets the result.
    func requestFollow(_ target: FollowTarget) {
        followRequest = target
    }

    /// Tracks `subject` (fractions of the output picture, origin top left) from `time` to the end
    /// of the overlay or title, and lets it move along.
    func follow(_ target: FollowTarget, subject: CGRect, at time: CMTime) async {
        followRequest = nil
        let range: ClosedRange<Double>
        switch target {
        case .overlay(let id):
            guard let overlay = overlays.first(where: { $0.id == id }) else { return }
            range = overlay.start...overlay.end
        case .title(let id):
            guard let title = titles.first(where: { $0.id == id }) else { return }
            range = title.start...title.end
        }
        let from = min(max(time.seconds, range.lowerBound), range.upperBound)
        let end = min(range.upperBound, totalDuration.seconds)
        guard end - from > 0.1 else {
            errorMessage = "Move the playhead into the overlay or title, before its end, to pick the subject there."
            return
        }
        guard var track = await trackRendered(subject, timeline: from...end) else { return }
        track = track.shifted(by: -range.lowerBound)
        switch target {
        case .overlay(let id):
            updateOverlay(id, undoName: "Follow Subject") { $0.layout.follow = FollowPath(track: track) }
        case .title(let id):
            updateTitle(id, undoName: "Follow Subject") { $0.follow = FollowPath(track: track) }
        }
    }

    func stopFollowing(_ target: FollowTarget) {
        switch target {
        case .overlay(let id): updateOverlay(id, undoName: "Stop Following") { $0.layout.follow = nil }
        case .title(let id): updateTitle(id, undoName: "Stop Following") { $0.follow = nil }
        }
    }

    /// Tracks in the rendered clips (without overlays and titles) over `timeline` seconds.
    private func trackRendered(_ subject: CGRect, timeline: ClosedRange<Double>) async -> TrackPath? {
        activity = Activity(message: "Tracking the subject…", progress: 0)
        defer { activity = nil }
        var plain = snapshot
        plain.overlays = []
        plain.titles = []
        plain.captions = Captions()
        do {
            let sequence = try await SequenceBuilder.build(plain, format: outputFormat)
            let size = sequence.renderSize
            let scale = min(1, MotionAnalysis.analysisWidth / max(size.width, 1))
            let small = CGSize(width: (size.width * scale / 2).rounded() * 2, height: (size.height * scale / 2).rounded() * 2)
            let composition = SequenceBuilder.makeVideoComposition(placements: sequence.placements, project: plain,
                                                                   renderSize: small, frameRate: sequence.frameRate)
            let source = MotionAnalysis.FrameSource.rendered(
                sequence.composition, videoComposition: composition,
                range: CMTimeRange(start: Timecode.time(seconds: timeline.lowerBound), end: Timecode.time(seconds: timeline.upperBound)))
            return try await MotionAnalysis.track(source, from: subject, interval: Self.sampleInterval(sequence.frameRate),
                                                  progress: progressHandler())
        } catch is CancellationError {
            return nil
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}

extension SampledPath {
    func shifted(by seconds: Double) -> SampledPath {
        SampledPath(start: start + seconds, interval: interval, values: values)
    }
}

extension TrackPath {
    func shifted(by seconds: Double) -> TrackPath {
        TrackPath(x: x.shifted(by: seconds), y: y.shifted(by: seconds), width: width.shifted(by: seconds),
                  height: height.shifted(by: seconds))
    }

    /// The same path measured in a reversed copy (time t there is `duration - t` in the original).
    func reversed(duration: Double) -> TrackPath {
        func flip(_ path: SampledPath) -> SampledPath {
            SampledPath(start: duration - path.end, interval: path.interval, values: path.values.reversed())
        }
        return TrackPath(x: flip(x), y: flip(y), width: flip(width), height: flip(height))
    }
}

// MARK: Split audio edits

extension EditorProject {
    /// Why a clip's sound can't be detached, or nil when it can.
    func detachProblem(_ id: Clip.ID) -> String? {
        guard let clip = clips.first(where: { $0.id == id }) else { return "No clip." }
        if !clip.playsAudio { return "The clip has no sound to detach." }
        if clip.changesSpeed { return "Only clips at normal speed can have their sound detached." }
        return nil
    }

    /// Moves a clip's sound to its own item in the voice-over row (where it can be moved and
    /// trimmed on its own) and mutes the clip.
    func detachAudio(_ id: Clip.ID) async {
        guard detachProblem(id) == nil, let clip = clips.first(where: { $0.id == id }),
              let segment = segments.first(where: { $0.id == id }) else { return }
        let range = segment.audioRange
        var voiceOver: VoiceOver
        do {
            voiceOver = try await VoiceOver.load(from: clip.url, start: range.start.seconds)
        } catch {
            errorMessage = "“\(clip.name)”: \(error.localizedDescription)"
            return
        }
        let sourceStart = max(clip.sourceRange.start.seconds + segment.audioStartDelta, 0)
        voiceOver.sourceRange = CMTimeRange(start: Timecode.time(seconds: sourceStart), duration: range.duration)
            .intersection(CMTimeRange(start: .zero, duration: voiceOver.fileDuration))
        voiceOver.audio = clip.audio
        voiceOver.audio.isMuted = false
        voiceOver.isDetachedSound = true
        insertDetachedSound(voiceOver, mutingClip: id)
    }
}
