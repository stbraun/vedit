# VEdit

A video editor for macOS that runs entirely on your Mac. It joins movies and still pictures into one video. It trims and splits clips, corrects colour and sound, and adds titles, overlays, subtitles, voice-overs and background music. Nothing is uploaded: there are no accounts and no cloud services. The only download is a macOS speech model for subtitles from speech, and only when you ask for it.

![VEdit icon](resrc/AppIcon.png)

## Features

- **Media:**
  - QuickTime (.mov) and MPEG-4 (.mp4, .m4v) movies.
  - Still pictures (JPEG, PNG, HEIC, TIFF, …), which become clips.
  - Drag and drop, File › Open, and the command line.
  - A media bin with thumbnails: import files, drag them onto the timeline, keep unused ones with the project.
- **Joining:**
  - Clips play one after another.
  - The output size and frame rate default to the largest clip; you can change both when exporting.
  - Clips of another shape are fitted or fill the frame.
- **Editing:**
  - Trim with handles or to the playhead; ripple, roll, slip and slide tools with a two-up preview.
  - Split at the playhead, duplicate and reorder.
  - Split at scene cuts found in the picture.
  - Select several clips to move or delete them or change their settings together; copy and paste clip settings.
  - J/K/L shuttle playback.
  - Mark in/out and ripple delete across clips.
  - Freeze frames and clips played backwards.
  - Snapping to clip edges, marks, markers, music beats, the playhead and other items.
  - Timeline markers with notes and colours.
  - Beat detection in the music; split clips on the beat.
  - Unlimited undo.
- **Picture:**
  - Exposure, contrast, saturation, temperature and tint.
  - Looks (Black & White, Sepia, Vivid, …) and 3D LUTs (.cube).
  - Crop, rotate and flip; fades from and to black.
  - Pan and zoom (Ken Burns) with presets and easing.
  - Picture keyframes for colour and framing within a clip.
  - Stabilization of shaky footage (Vision image registration).
  - Denoise, sharpen and vignette.
  - Speed from 0.25× to 4×, constant or as a speed ramp with presets.
  - Colour grading: lift, gamma and gain wheels and RGB curves.
  - Scopes: histogram, waveform and vectorscope.
  - Blur or pixelate faces (found automatically) and regions, fixed or tracked through the clip.
  - Cross-dissolve and dip-to-black transitions.
- **Sound:**
  - Per-clip volume, mute and fades, with waveforms in the timeline; volume keyframes drawn as a line over the waveform.
  - J- and L-cuts, and detaching a clip's sound to edit it on its own.
  - Cleanup and EQ: low cut, three-band EQ, noise reduction and compression, with an "Enhance voice" preset.
  - Loudness normalization to -14, -16 or -23 LUFS.
  - Background music with volume, fades and looping.
  - Voice-overs recorded from the microphone or added from files, with ducking of the music (and optionally the clip sound).
- **Titles and graphics:**
  - Text over the video, with position, size, colour, background box, timing and fades.
  - Templates and styles (lower third, banner, typewriter, …), a second line, and animations (slide, pop, typewriter).
  - Shapes: rectangles, ellipses and arrows.
  - Titles and overlays that follow a tracked subject.
- **Overlays and picture-in-picture:**
  - Logos, watermarks or a second video over the main picture.
  - Position presets, size, opacity, frame, fades and stacking order.
  - The overlay's own sound, if you want it.
  - Keyframe animation of position, size and opacity.
  - Green and blue screen keying with spill removal, or background removal behind people without a green screen.
- **Subtitles and chapters:**
  - Subtitles edited in the app or imported from SRT; SRT export.
  - Subtitles from speech, recognised on the Mac (macOS speech models).
  - Burnt into the picture, or exported as a subtitle track viewers switch on and off.
  - Chapter markers, exported as the movie's chapter list.
- **Projects:**
  - Save and open `.veditproj` files (JSON).
  - Media are referenced, not copied: by absolute and relative path, so a project folder can be moved.
  - Open Recent, and autosave with recovery after a crash.
- **Export:**
  - H.264, HEVC or ProRes 422, or the original quality without re-encoding.
  - .mov or .mp4 files.
  - Choose the output size and frame rate.
  - Subtitle track and chapters, with every encoding.
  - The current frame as PNG, JPEG, HEIC or TIFF; a range as an animated GIF.

Built-in help: **Help › VEdit Help** (⌘?). The [user manual](docs/MANUAL.md) explains every feature and walks through common tasks step by step. For developers, [Architecture and Design](docs/ARCHITECTURE.md) describes the structure, the external interfaces and the reasons behind the design.

## Requirements

- macOS 26 or later.
- Xcode 26 (Swift 6.2 or later) to build.
- [ffmpeg](https://ffmpeg.org) to generate the sample media the tests use (`brew install ffmpeg`); not needed to run the app.

## Build and install

```sh
make app       # build dist/VEdit.app (release, signed ad hoc)
make install   # build it and copy it to ~/Applications
make run       # or: start it from the sources
```

To sign with a certificate instead of ad hoc, set `VEDIT_SIGN_IDENTITY` to an identity listed by `security find-identity -v -p codesigning`.

`make help` lists all tasks.

## Usage

1. **File › Open…** (⌘O) or drop movies and pictures on the window. They are joined in order.
2. Press Space to play. Click or drag in the timeline to scrub.
3. Drag the ends of a clip to trim it. Select a clip and open the inspector (⌥⌘I) for its **Video** and **Audio** settings. Use the **Text**, **Overlays** and **Subtitles** tabs for titles, overlays, subtitles and chapters.
4. **File › Save Project** (⌘S) keeps your work. **File › Export…** (⌘E) writes the finished movie.

From the command line: `swift run VEdit a.mov b.mp4 photo.jpg` joins the files, and `swift run VEdit project.veditproj` opens a project.

### Keyboard shortcuts

| Keys | Action |
| --- | --- |
| ⌘N / ⌘O / ⌘S / ⇧⌘S | New, open, save, save project as |
| ⌘I / ⇧⌘I / ⇧⌘M | Add clips / import media into the bin / add background music |
| ⌥⌘A / ⌥⌘C / ⌥⌘V | Select all clips / copy / paste clip settings |
| ⌘E / ⇧⌘E / ⌥⌘E | Export / export current frame / export animated GIF |
| Space, ← →, ⇧← ⇧→, Home, End | Play/pause, frame step, 1 s jump, start, end |
| J / K / L | Shuttle backwards / stop / forwards (again for faster) |
| ⌥I / ⌥O | Trim start / end to playhead |
| ⌘B / ⌘D / ⌥F | Split at playhead / duplicate clip / freeze frame |
| I / O / ⌥X | Mark in / mark out / clear marks |
| M / ⌥← / ⌥→ | Add marker / go to previous / next marker |
| ⇧⌫ | Ripple delete the marked range |
| ⌥⌘← / ⌥⌘→ | Move the selected clips left / right |
| ⌘T / ⇧⌘O | Add title / overlay at playhead |
| ⌥T / ⌥M | Add subtitle / chapter marker at playhead |
| ⌥R | Start or stop recording a voice-over |
| ⌫ | Remove the selected title, overlay, subtitle, voice-over or clip |
| N | Snapping on or off |
| ⌥⌘I / ⌥⌘S / ⌥⌘B | Show or hide the inspector / scopes / media bin |
| ⌘? | VEdit Help |

## Project files

A `.veditproj` file is JSON (format version 1). It contains:

- the clips in order, with trim ranges as exact time values;
- picture, sound, speed and transition settings, including pan and zoom, speed ramps, grading, blur (with tracked regions), cleanup, freeze frames, reversed clips, stabilization, picture and volume keyframes, and J/L-cuts;
- titles (with styles, animations and shapes), overlays (with keyframes, keying and subject following), background music and normalization;
- subtitles, chapters, timeline markers, voice-overs (including detached clip sound) and ducking;
- the output size and frame rate;
- media bin files that aren't used on the timeline.

Each media reference stores an absolute path and a path relative to the project file. When opening, VEdit looks for each file in this order:

1. the absolute path;
2. the relative path;
3. the file name next to the project.

LUTs are embedded, so a project doesn't depend on the .cube file.

The format version goes up when a release stores something new. VEdit opens older projects, but refuses one saved in a newer format, because saving it would lose the settings it doesn't know.

## Development

```sh
make samples   # create test media in Samples/ (ffmpeg)
make test      # run the tests (Swift Testing)
make icon      # redraw the app icon (scripts/make-icon.swift)
```

The app is a single Swift package with no third-party dependencies. It uses SwiftUI and AppKit for the interface, AVFoundation for composition, playback and export, and Core Image for rendering. [CLAUDE.md](CLAUDE.md) describes the architecture and the conventions.

### Versioning

The version lives in `Config/Version.xcconfig` and follows [semantic versioning](https://semver.org). `make bump` raises it, commits the change and tags it `vX.Y.Z`. The default is a patch release; use `PART=minor`, `PART=major` or `VERSION=x.y.z` for others. `make app` writes the version into the bundle's Info.plist, and About VEdit shows it.

## License

MIT; see [LICENSE.txt](LICENSE.txt).
