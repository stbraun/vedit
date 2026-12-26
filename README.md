# VEdit

A video editor for macOS that runs entirely on your Mac. It joins movies and still pictures into one video. It trims and splits clips, corrects colour and sound, and adds titles, overlays and background music. Nothing is uploaded: there are no accounts, no cloud services and no network access.

![VEdit icon](resrc/AppIcon.png)

## Features

- **Media:**
  - QuickTime (.mov) and MPEG-4 (.mp4, .m4v) movies.
  - Still pictures (JPEG, PNG, HEIC, TIFF, …), which become clips.
  - Drag and drop, File › Open, and the command line.
- **Joining:**
  - Clips play one after another.
  - The output size and frame rate default to the largest clip; you can change both when exporting.
  - Clips of another shape are fitted or fill the frame.
- **Editing:**
  - Trim with handles or to the playhead.
  - Split at the playhead, duplicate and reorder.
  - Mark in/out and ripple delete across clips.
  - Unlimited undo.
- **Picture:**
  - Exposure, contrast, saturation, temperature and tint.
  - Looks (Black & White, Sepia, Vivid, …) and 3D LUTs (.cube).
  - Crop, rotate and flip; fades from and to black.
  - Speed from 0.25× to 4×.
  - Cross-dissolve and dip-to-black transitions.
- **Sound:**
  - Per-clip volume, mute and fades, with waveforms in the timeline.
  - Loudness normalization to -14, -16 or -23 LUFS.
  - Background music with volume, fades and looping.
- **Titles:** text over the video, with position, size, colour, background box, timing and fades.
- **Overlays and picture-in-picture:**
  - Logos, watermarks or a second video over the main picture.
  - Position presets, size, opacity, frame, fades and stacking order.
  - The overlay's own sound, if you want it.
- **Projects:**
  - Save and open `.veditproj` files (JSON).
  - Media are referenced, not copied: by absolute and relative path, so a project folder can be moved.
- **Export:**
  - H.264, HEVC or ProRes 422, or the original quality without re-encoding.
  - .mov or .mp4 files.
  - Choose the output size and frame rate.

Built-in help: **Help › VEdit Help** (⌘?).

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
3. Drag the ends of a clip to trim it. Select a clip and open the inspector (⌥⌘I) for its **Video** and **Audio** settings. Use the **Text** and **Overlays** tabs for titles and overlays.
4. **File › Save Project** (⌘S) keeps your work. **File › Export…** (⌘E) writes the finished movie.

From the command line: `swift run VEdit a.mov b.mp4 photo.jpg` joins the files, and `swift run VEdit project.veditproj` opens a project.

### Keyboard shortcuts

| Keys | Action |
| --- | --- |
| ⌘N / ⌘O / ⌘S / ⇧⌘S | New, open, save, save project as |
| ⌘I / ⇧⌘M | Add clips / add background music |
| ⌘E | Export |
| Space, ← →, ⇧← ⇧→, Home, End | Play/pause, frame step, 1 s jump, start, end |
| ⌥I / ⌥O | Trim start / end to playhead |
| ⌘B / ⌘D | Split at playhead / duplicate clip |
| I / O / ⌥X | Mark in / mark out / clear marks |
| ⇧⌫ | Ripple delete the marked range |
| ⌥⌘← / ⌥⌘→ | Move clip left / right |
| ⌘T / ⇧⌘O | Add title / overlay at playhead |
| ⌫ | Remove the selected title, overlay or clip |
| ⌥⌘I | Show or hide the inspector |
| ⌘? | VEdit Help |

## Project files

A `.veditproj` file is JSON (format version 1). It contains:

- the clips in order, with trim ranges as exact time values;
- picture, sound, speed and transition settings;
- titles, overlays, background music and normalization;
- the output size and frame rate.

Each media reference stores an absolute path and a path relative to the project file. When opening, VEdit looks for each file in this order:

1. the absolute path;
2. the relative path;
3. the file name next to the project.

LUTs are embedded, so a project doesn't depend on the .cube file.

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
