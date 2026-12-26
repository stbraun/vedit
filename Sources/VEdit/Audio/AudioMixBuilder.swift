import AVFoundation

/// Turns per-source levels (gain, mute, fades, normalization, transition crossfades) into an
/// AVAudioMix for a joined sequence. Used for both preview and export, so they sound the same.
@MainActor
enum AudioMixBuilder {
    static func build(for sequence: JoinedSequence, project: ProjectSnapshot, analyses: AudioAnalysisStore) -> AVAudioMix? {
        var inputs: [CMPersistentTrackID: AVMutableAudioMixInputParameters] = [:]
        // Cleanup (EQ, noise reduction, compression) per track, by time: clips share tracks.
        var cleanups: [CMPersistentTrackID: [AudioCleanupSchedule.Entry]] = [:]
        func addCleanup(_ cleanup: AudioCleanup?, track: CMPersistentTrackID, range: CMTimeRange) {
            guard let cleanup, !cleanup.isNeutral else { return }
            cleanups[track, default: []].append(.init(start: range.start.seconds, end: range.end.seconds, cleanup: cleanup))
        }
        func input(for trackID: CMPersistentTrackID) -> AVMutableAudioMixInputParameters {
            if let existing = inputs[trackID] { return existing }
            let created = AVMutableAudioMixInputParameters()
            created.trackID = trackID
            inputs[trackID] = created
            return created
        }

        // Music (and optionally the other sound) is lowered while voice-overs speak.
        let ducking = project.ducking
        let duckIntervals = ducking.intervals(sequence.voiceOverPlacements.compactMap { placement in
            guard let voiceOver = project.voiceOvers.first(where: { $0.id == placement.voiceOverID }),
                  !voiceOver.audio.isMuted, !voiceOver.isDetachedSound else { return nil }
            return (placement.timeRange.start.seconds, placement.timeRange.end.seconds)
        })
        let ducks = ducking.isEnabled && !duckIntervals.isEmpty
        /// The ducking factor and its breakpoints in the local time of something starting at `offset`.
        func duck(_ applies: Bool, offset: Double) -> (factor: (Double) -> Double, breakpoints: [Double]) {
            guard ducks, applies else { return ({ _ in 1 }, []) }
            return ({ ducking.factor(at: offset + $0, intervals: duckIntervals) },
                    ducking.breakpoints(duckIntervals).map { $0 - offset })
        }
        let ducksOtherSound = ducking.includesClipSound

        for placement in sequence.placements {
            guard let trackID = placement.audioTrackID,
                  let clip = project.clips.first(where: { $0.id == placement.clipID }) else { continue }
            let segment = placement.segment
            // The sound's own range: with a split edit it starts or ends away from the picture.
            let soundRange = segment.audioRange
            let lead = segment.audioStartDelta
            let normalization = AudioLevels.normalizationGainDB(
                analyses.analysis(for: clip.url), range: clip.sourceRange, normalization: project.normalization)
            let level = Double(AudioLevels.linear(AudioLevels.totalGainDB(clip.audio, normalizationDB: normalization)))
            let duration = soundRange.duration.seconds
            let overlapIn = segment.overlapIn.seconds, overlapOut = segment.overlapOut.seconds
            let kindIn = segment.transitionIn?.kind, kindOut = clip.transition?.kind
            let settings = clip.audio
            let ducked = duck(ducksOtherSound, offset: soundRange.start.seconds)
            let clock = clip.sourceClock(timelineStart: 0)
            let keyframed = settings.volumeKeyframes?.isEmpty == false
            let sourceStart = clip.sourceRange.start.seconds, rate = clip.rate
            /// Media seconds at `t` seconds into the sound.
            let mediaTime = { (t: Double) -> Double in
                segment.hasSplitEdit ? sourceStart + (t + lead) * rate : clock.mediaTime(at: t)
            }
            let envelope = { (t: Double) -> Double in
                level * AudioLevels.fadeEnvelope(at: t, duration: duration, settings: settings)
                    * transitionIn(at: t, overlap: overlapIn, kind: kindIn)
                    * transitionOut(at: duration - t, overlap: overlapOut, kind: kindOut)
                    * ducked.factor(t)
                    * (keyframed ? Double(AudioLevels.linear(settings.keyframeGainDB(at: mediaTime(t)))) : 1)
            }
            let (fadeIn, fadeOut) = AudioLevels.fades(settings, duration: duration)
            let keyframeTimes = (settings.volumeKeyframes ?? []).map {
                clip.timelineOffset(atSourceOffset: $0.time - sourceStart) - lead
            }
            let breakpoints: [Double] = [
                0, overlapIn / 2, overlapIn, fadeIn,
                duration - fadeOut, duration - overlapOut, duration - overlapOut / 2, duration,
            ] + ducked.breakpoints + keyframeTimes
            emit(envelope, over: soundRange, breakpoints: breakpoints, to: input(for: trackID))
            addCleanup(settings.cleanup, track: trackID, range: soundRange)
        }

        if let trackID = sequence.musicTrackID, let coverage = sequence.musicCoverage, let music = project.music {
            let normalization = AudioLevels.normalizationGainDB(
                analyses.analysis(for: music.url), range: CMTimeRange(start: .zero, duration: music.duration),
                normalization: project.normalization)
            let level = Double(AudioLevels.linear(AudioLevels.totalGainDB(music.audio, normalizationDB: normalization)))
            let duration = coverage.duration.seconds
            let settings = music.audio
            let (fadeIn, fadeOut) = AudioLevels.fades(settings, duration: duration)
            let ducked = duck(true, offset: coverage.start.seconds)
            emit({ level * AudioLevels.fadeEnvelope(at: $0, duration: duration, settings: settings) * ducked.factor($0) },
                 over: coverage, breakpoints: [0, fadeIn, duration - fadeOut, duration] + ducked.breakpoints,
                 to: input(for: trackID))
            addCleanup(settings.cleanup, track: trackID, range: coverage)
        }

        for placement in sequence.overlayPlacements {
            guard let trackID = placement.audioTrackID,
                  let overlay = project.overlays.first(where: { $0.id == placement.overlayID }) else { continue }
            let clip = overlay.clip
            let normalization = AudioLevels.normalizationGainDB(
                analyses.analysis(for: clip.url), range: clip.sourceRange, normalization: project.normalization)
            let level = Double(AudioLevels.linear(AudioLevels.totalGainDB(clip.audio, normalizationDB: normalization)))
            let duration = placement.timeRange.duration.seconds
            let settings = clip.audio
            let (fadeIn, fadeOut) = AudioLevels.fades(settings, duration: duration)
            let ducked = duck(ducksOtherSound, offset: placement.timeRange.start.seconds)
            emit({ level * AudioLevels.fadeEnvelope(at: $0, duration: duration, settings: settings) * ducked.factor($0) },
                 over: placement.timeRange, breakpoints: [0, fadeIn, duration - fadeOut, duration] + ducked.breakpoints,
                 to: input(for: trackID))
            addCleanup(settings.cleanup, track: trackID, range: placement.timeRange)
        }

        for placement in sequence.voiceOverPlacements {
            guard let voiceOver = project.voiceOvers.first(where: { $0.id == placement.voiceOverID }) else { continue }
            let normalization = AudioLevels.normalizationGainDB(
                analyses.analysis(for: voiceOver.url), range: voiceOver.sourceRange, normalization: project.normalization)
            let level = Double(AudioLevels.linear(AudioLevels.totalGainDB(voiceOver.audio, normalizationDB: normalization)))
            let duration = placement.timeRange.duration.seconds
            let settings = voiceOver.audio
            let (fadeIn, fadeOut) = AudioLevels.fades(settings, duration: duration)
            // Voice-overs play at normal speed: media time = source start + offset.
            let sourceStart = voiceOver.sourceRange.start.seconds
            let keyframed = settings.volumeKeyframes?.isEmpty == false
            emit({ level * AudioLevels.fadeEnvelope(at: $0, duration: duration, settings: settings)
                    * (keyframed ? Double(AudioLevels.linear(settings.keyframeGainDB(at: sourceStart + $0))) : 1) },
                 over: placement.timeRange,
                 breakpoints: [0, fadeIn, duration - fadeOut, duration] + (settings.volumeKeyframes ?? []).map { $0.time - sourceStart },
                 to: input(for: placement.audioTrackID))
            addCleanup(settings.cleanup, track: placement.audioTrackID, range: placement.timeRange)
        }

        for (trackID, entries) in cleanups {
            input(for: trackID).audioTapProcessor = AudioCleanupTap.make(AudioCleanupSchedule(entries: entries))
        }

        guard !inputs.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = inputs.keys.sorted().compactMap { inputs[$0] }
        return mix
    }

    /// Files whose analysis the mix depends on.
    static func analyzedURLs(_ project: ProjectSnapshot) -> [URL] {
        project.clips.filter(\.playsAudio).map(\.url) + (project.music.map { [$0.url] } ?? [])
            + project.overlays.filter(\.isAudible).map(\.clip.url) + project.voiceOvers.map(\.url)
    }

    /// Incoming clip during a transition: rises over the overlap (dissolve) or over its second
    /// half (dip to black, where the outgoing clip has gone silent first).
    private static func transitionIn(at t: Double, overlap: Double, kind: Transition.Kind?) -> Double {
        guard overlap > 0, t < overlap else { return 1 }
        switch kind ?? .crossDissolve {
        case .crossDissolve: return max(t, 0) / overlap
        case .dipToBlack: return max(0, (t - overlap / 2) / (overlap / 2))
        }
    }

    /// Outgoing clip, mirrored: `remaining` is the time left until the clip ends.
    private static func transitionOut(at remaining: Double, overlap: Double, kind: Transition.Kind?) -> Double {
        transitionIn(at: remaining, overlap: overlap, kind: kind)
    }

    /// Writes `envelope` (seconds from the start of `range` → linear level) as volume ramps.
    ///
    /// Every stretch is an explicit ramp (a flat one where the level is constant): AVFoundation
    /// interpolates linearly between consecutive `setVolume(_:at:)` points rather than holding each
    /// value. Between breakpoints, a stretch where several factors change at once (and so isn't
    /// linear) is split into short ramps.
    private static func emit(_ envelope: (Double) -> Double, over range: CMTimeRange, breakpoints: [Double],
                             to input: AVMutableAudioMixInputParameters) {
        let duration = range.duration.seconds
        let points = Set(breakpoints.map { min(max($0, 0), duration) }).sorted()
        for (a, b) in zip(points, points.dropFirst()) where b - a > 1e-6 {
            let startLevel = envelope(a), endLevel = envelope(b - 1e-6)
            let isLinear = abs(envelope((a + b) / 2) - (startLevel + endLevel) / 2) < 1e-4
            let steps = isLinear ? 1 : max(2, Int(((b - a) / 0.05).rounded(.up)))
            for step in 0..<steps {
                let t0 = a + (b - a) * Double(step) / Double(steps)
                let t1 = a + (b - a) * Double(step + 1) / Double(steps)
                let start = range.start + Timecode.time(seconds: t0)
                let end = step == steps - 1 && b == duration ? range.end : range.start + Timecode.time(seconds: t1)
                guard end > start else { continue }
                input.setVolumeRamp(fromStartVolume: Float(envelope(t0)), toEndVolume: Float(envelope(min(t1, b - 1e-6))),
                                    timeRange: CMTimeRange(start: start, end: end))
            }
        }
    }
}
