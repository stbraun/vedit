---
name: vedit-media-pipeline
description: 'How VEdit builds, renders, mixes and exports video: composition, custom compositor, Core Image rendering, audio mix, still images and project files. Use when adding or changing a clip, picture, sound, title or overlay setting, touching SequenceBuilder, VideoCompositor, FrameRenderer, AudioMixBuilder, Exporter or ProjectFile, or debugging playback/export hangs.'
user-invocable: true
---

# VEdit Media Pipeline

## Flow
1. `EditorProject` holds the edit: clips (`Clip`: source range, `VideoSettings`,
   `AudioSettings`, speed, transition, freeze length, reversed copy), titles,
   overlays, music, normalization, `captions` (subtitles, chapters, burn-in
   style), voice-overs with `ducking`, and output size and frame rate.
2. `TimelineLayout.segments` places clips on the timeline. A transition
   overlaps the next clip; speed scales the duration. A `SpeedRamp` (speed
   points over the used source, linear in between) maps source ↔ timeline
   time exactly (`Clip.sourceOffset`/`timelineOffset`); `TimelineLayout`
   uses these for `sourceTime`/`timelineTime`.
3. `SequenceBuilder` makes an `AVMutableComposition`:
   - clips use one video/audio track pair, and A/B pairs only when a
     transition overlaps (`needsSecondTrack`), so passthrough exports have a
     single track of each kind; speed uses `scaleTimeRange`, a ramp is
     inserted as short pieces (`SpeedRamp.pieces`, about 2 frames each, at
     most 200), each scaled to its average speed;
   - every overlay gets its own video track, plus an audio track when it has sound;
   - music is on its own track, looped if requested;
   - every voice-over gets its own audio track (`voiceOverPlacements`).
   - Freeze frames scale one frame to their length. Reversed clips play a
     reversed ProRes copy (`ReversedMovie`, cached in
     `~/Library/Caches/VEdit/Reversed`); `clip.asset` is that copy, and
     `sourceRange` is in its time. Both are silent (`playsAudio`).
4. `makeVideoComposition` creates `CompositionInstruction`s (layers,
   transition, overlays, titles) for the custom `VideoCompositor`, which
   draws through `FrameRenderer` (Core Image, Rec. 709). Titles are
   `ProjectSnapshot.renderedTitles`: titles plus burnt-in subtitles.
   - `VideoSettings.motion` (Ken Burns) zooms and pans the placed picture.
   - Overlays resolve their keyframed layout at the frame time, and
     `chromaKey` keys them through a cached colour cube.
   - Order for a clip: rotate/flip, `PrivacyBlur` (Vision face rectangles
     plus fixed regions, blur or pixelate through a mask), crop, colour,
     `ColorGrade` (`CIColorCurves` with a cached 256-entry table). For
     overlays: blur, `removesBackground` (person segmentation), chroma key.
5. `AudioMixBuilder` creates explicit volume ramps for gain, mute, fades,
   loudness normalization (from `AudioAnalysisStore`), music, overlay sound
   and voice-overs. `Ducking` lowers the music (optionally clip and overlay
   sound) under unmuted voice-overs; its breakpoints go into `emit`.
   `AudioCleanup` is not a volume ramp: `addCleanup` sets one
   `MTAudioProcessingTap` (`AudioCleanupTap`) per input track, with an
   `AudioCleanupSchedule`; the tap finds the DSP by the composition time of
   each buffer (`MTAudioProcessingTapGetSourceAudio`'s time range).
6. `Exporter` runs `AVAssetExportSession` with the composition, video
   composition and audio mix. It checks preset/container compatibility, and
   passthrough only when nothing needs re-encoding.
   - With `MovieExtras`, `MovieTextTracks.add` then rewrites the file: every
     track copied as is, plus a tx3g subtitle track and a chapter text track
     associated with the video (`.chapterList`). Works for .mov and .mp4.
7. `FrameExporter` (single frames, `AVAssetImageGenerator`) and `GIFExporter`
   (ImageIO) render through the same video composition.

## Adding a setting
- Add a Codable field to the settings type, with a neutral default.
- Add it to the right rebuild key in `EditorProject`:
  - `sequenceKey`: rebuilds the player item;
  - `audioKey`: swaps the audio mix;
  - `videoKey`: swaps the video composition.
- Count it in `hasVideoChanges`/`hasAudioChanges` (passthrough export) and in
  the undo snapshot.
- Store it in `ProjectFile` (keep format version 1 compatible: decode with a
  default if missing).
- Render it in `FrameRenderer` or mix it in `AudioMixBuilder`.
- Add an inspector control (`InspectorSlider` and friends), help text, and a test
  that renders frames or reads the mix back.

## Rules
- Timeline times use timescale 600000 (`Timecode.time`). A 1e9 timescale
  made export hang.
- Don't block the cooperative pool or park GCD threads. Long work goes on an
  `OperationQueue` (analysis and stills: max 2 at a time) or uses async AVFoundation
  loading.
- Stills (`StillImage`): ProRes 4444 movies in
  `~/Library/Caches/VEdit/Stills/<sha256>.mov`, 600 s long, default clip
  range 5 s. Writing is de-duplicated per file, with unique partial names.
- Crop rounds to whole pixels explicitly. Temperature and tint follow
  `CITemperatureAndTint` (the direction was inverted once; there are tests).
- Project media: absolute path plus a path relative to the project file.
  Relinking tries absolute, then relative, then the project's folder. LUTs
  are embedded.
