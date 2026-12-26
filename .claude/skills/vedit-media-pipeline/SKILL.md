---
name: vedit-media-pipeline
description: 'How VEdit builds, renders, mixes and exports video: composition, custom compositor, Core Image rendering, audio mix, still images and project files. Use when adding or changing a clip, picture, sound, title or overlay setting, touching SequenceBuilder, VideoCompositor, FrameRenderer, AudioMixBuilder, Exporter or ProjectFile, or debugging playback/export hangs.'
user-invocable: true
---

# VEdit Media Pipeline

## Flow
1. `EditorProject` holds the edit: clips (`Clip`: source range, `VideoSettings`,
   `AudioSettings`, speed, transition), titles, overlays, music, normalization,
   and output size and frame rate.
2. `TimelineLayout.segments` places clips on the timeline. A transition
   overlaps the next clip; speed scales the duration.
3. `SequenceBuilder` makes an `AVMutableComposition`:
   - clips alternate between A and B video/audio tracks, and speed uses `scaleTimeRange`;
   - every overlay gets its own video track, plus an audio track when it has sound;
   - music is on its own track, looped if requested.
4. `makeVideoComposition` creates `CompositionInstruction`s (layers,
   transition, overlays, titles) for the custom `VideoCompositor`, which
   draws through `FrameRenderer` (Core Image, Rec. 709).
5. `AudioMixBuilder` creates explicit volume ramps for gain, mute, fades,
   loudness normalization (from `AudioAnalysisStore`), music and overlay sound.
6. `Exporter` runs `AVAssetExportSession` with the composition, video
   composition and audio mix. It checks preset/container compatibility, and
   passthrough only when nothing needs re-encoding.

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
