import AVFoundation

/// Turns per-source levels (gain, mute, fades, normalization) into an AVAudioMix for a joined
/// sequence. Used for both preview and export, so they sound the same.
@MainActor
enum AudioMixBuilder {
    static func build(for sequence: JoinedSequence, project: ProjectSnapshot, analyses: AudioAnalysisStore) -> AVAudioMix? {
        var parameters: [AVAudioMixInputParameters] = []

        if let trackID = sequence.clipAudioTrackID {
            let input = AVMutableAudioMixInputParameters()
            input.trackID = trackID
            var start = CMTime.zero
            for clip in project.clips {
                let range = CMTimeRange(start: start, duration: clip.usedDuration)
                start = range.end
                guard clip.hasAudio else { continue }
                let normalization = AudioLevels.normalizationGainDB(
                    analyses.analysis(for: clip.url), range: clip.sourceRange, normalization: project.normalization)
                apply(clip.audio, normalizationDB: normalization, over: range, to: input)
            }
            parameters.append(input)
        }

        if let trackID = sequence.musicTrackID, let coverage = sequence.musicCoverage, let music = project.music {
            let input = AVMutableAudioMixInputParameters()
            input.trackID = trackID
            let normalization = AudioLevels.normalizationGainDB(
                analyses.analysis(for: music.url), range: CMTimeRange(start: .zero, duration: music.duration),
                normalization: project.normalization)
            apply(music.audio, normalizationDB: normalization, over: coverage, to: input)
            parameters.append(input)
        }

        guard !parameters.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = parameters
        return mix
    }

    /// Files whose analysis the mix depends on.
    static func analyzedURLs(_ project: ProjectSnapshot) -> [URL] {
        project.clips.filter(\.hasAudio).map(\.url) + (project.music.map { [$0.url] } ?? [])
    }

    /// Volume for one source placed at `range` on the timeline: constant level with optional
    /// linear fade-in at the start and fade-out at the end.
    ///
    /// Every stretch is an explicit ramp (a flat one for the constant part): AVFoundation
    /// interpolates linearly between consecutive `setVolume(_:at:)` points rather than holding
    /// each value, so a plain `setVolume` would drift towards the next clip's level.
    private static func apply(_ settings: AudioSettings, normalizationDB: Double, over range: CMTimeRange,
                              to input: AVMutableAudioMixInputParameters) {
        let level = AudioLevels.linear(AudioLevels.totalGainDB(settings, normalizationDB: normalizationDB))
        let (fadeIn, fadeOut) = level > 0
            ? AudioLevels.fades(settings, duration: range.duration.seconds) : (0, 0)
        let constantStart = range.start + Timecode.time(seconds: fadeIn)
        let constantEnd = range.end - Timecode.time(seconds: fadeOut)

        if fadeIn > 0 {
            input.setVolumeRamp(fromStartVolume: 0, toEndVolume: level,
                                timeRange: CMTimeRange(start: range.start, end: constantStart))
        }
        if constantEnd > constantStart {
            input.setVolumeRamp(fromStartVolume: level, toEndVolume: level,
                                timeRange: CMTimeRange(start: constantStart, end: constantEnd))
        }
        if fadeOut > 0 {
            input.setVolumeRamp(fromStartVolume: level, toEndVolume: 0,
                                timeRange: CMTimeRange(start: constantEnd, end: range.end))
        }
    }
}
