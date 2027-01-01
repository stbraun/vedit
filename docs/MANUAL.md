# VEdit User Manual

VEdit is a video editor for macOS that runs entirely on your Mac. It joins
movies and pictures into one video, trims and splits them, corrects picture and
sound, and adds titles, graphics, overlays, music, narration and subtitles.
Nothing is uploaded: all analysis (faces, speech, beats, camera shake) happens
on your computer.

This manual has three parts:

- **Part 1, Basics**: the window, how a project works, and moving around the timeline.
- **Part 2, Features**: every tool, chapter by chapter.
- **Part 3, Use cases**: common jobs from start to finish, step by step.

The shortcut table is at the end. The same information is in the app under
**Help › VEdit Help** (⌘?).

---

## Contents

**Part 1, Basics**
1. [Installing and starting](#1-installing-and-starting)
2. [The window](#2-the-window)
3. [How a project works](#3-how-a-project-works)
4. [Moving around the timeline](#4-moving-around-the-timeline)

**Part 2, Features**

5. [Bringing in media](#5-bringing-in-media)
6. [Editing clips](#6-editing-clips)
7. [Trim tools: ripple, roll, slip and slide](#7-trim-tools-ripple-roll-slip-and-slide)
8. [Picture](#8-picture)
9. [Motion: stabilizing and tracking](#9-motion-stabilizing-and-tracking)
10. [Sound](#10-sound)
11. [Music and beats](#11-music-and-beats)
12. [Voice-overs and ducking](#12-voice-overs-and-ducking)
13. [Titles and graphics](#13-titles-and-graphics)
14. [Overlays and picture-in-picture](#14-overlays-and-picture-in-picture)
15. [Subtitles and chapters](#15-subtitles-and-chapters)
16. [Markers](#16-markers)
17. [Projects](#17-projects)
18. [Exporting](#18-exporting)

**Part 3, Use cases**

19. [Step-by-step use cases](#19-step-by-step-use-cases)

**Reference**

20. [Keyboard shortcuts](#20-keyboard-shortcuts)
21. [Troubleshooting and limits](#21-troubleshooting-and-limits)

---

# Part 1: Basics

## 1. Installing and starting

- **Requirements:** macOS 26 or later.
- **Prebuilt app:** download `VEdit-x.y.z.zip` from the GitHub releases page and
  unzip it. Move `VEdit.app` to your Applications folder. The app is signed but
  not notarized by Apple, so on the first start Control-click it and choose
  **Open**, or allow it under **System Settings › Privacy & Security**.
- **From the source code:** run `make install` in the repository. It builds the
  app and copies it to `~/Applications`.

There are three ways to start VEdit with files:

- open the app and choose **File › Open…** (⌘O);
- drop movies or pictures on the window or on the Dock icon;
- in Finder, choose **Open With › VEdit**. If a project is already open, the
  files are added to the end of its timeline.

## 2. The window

```
┌──────────────┬──────────────────────────────────┬────────────┐
│  Media bin   │            Preview               │ Inspector  │
│  (⌥⌘B)       │      (Scopes beside it, ⌥⌘S)     │  (⌥⌘I)     │
│              ├──────────────────────────────────┤ Video      │
│              │  Transport: time, play, step     │ Audio      │
│              ├──────────────────────────────────┤ Text       │
│              │  Timeline header: trim tools,    │ Overlays   │
│              │  Add Clips, zoom                 │ Subtitles  │
│              │  Ruler, markers, chapters        │            │
│              │  Titles row / Overlays row       │            │
│              │  Clips (thumbnails + waveform)   │            │
│              │  Voice-overs / Subtitles rows    │            │
│              │  Music row (with beat ticks)     │            │
└──────────────┴──────────────────────────────────┴────────────┘
```

- **Preview:** shows the finished picture at the playhead, with all colour,
  titles, overlays and subtitles applied.
- **Transport bar:** shows the time at the playhead, the total time, and buttons
  to play and step through frames.
- **Timeline:** shows the video from left to right.
  - Clips show thumbnails and, below them, a waveform of their sound.
  - Rows for titles, overlays, voice-overs, subtitles and music appear as soon
    as the project has such items.
- **Inspector:** shows the settings of the selected item, in five tabs:
  - **Video:** picture settings of the selected clip;
  - **Audio:** sound of the selected clip, music, voice-overs and ducking;
  - **Text:** titles and shapes;
  - **Overlays:** pictures and movies placed over the main video;
  - **Subtitles:** subtitles and chapters.

  For an exact setting, click the number next to a slider and type a new one.
  Return, Tab or a click elsewhere applies it, Esc cancels. The unit can be left
  out, decimals can use a point or a comma, and a number outside the slider's
  range is set to the nearest limit. Double-click the number to reset the
  setting, where it has a default.
- **Media bin** (View › Show Media Bin, ⌥⌘B): every file in the project, used
  on the timeline or not.
- **Scopes** (View › Show Scopes, ⌥⌘S): a histogram, waveform or vectorscope of
  the preview.

Right-click any clip, title, overlay, voice-over, marker or the music row for a
menu of what you can do with it.

## 3. How a project works

- **Non-destructive:** VEdit never changes your files. Every edit is a setting
  stored in the project, and a new movie file is written only when you export.
- **Clips:** a clip is a movie or picture on the timeline. It plays a part of
  its file (its *trim range*), with its own picture and sound settings.
  Splitting a clip makes two clips from the same file.
- **Output format:** the finished video is as large as the largest clip, at its
  frame rate. Clips of another shape are fitted into the frame with black bars,
  or fill it with the edges cropped (**Framing** in the Video tab). You can
  change the size and frame rate when exporting.
- **Undo:** every change can be undone with ⌘Z and redone with ⇧⌘Z, back to the
  last 100 steps. The Edit menu names the step
  that will be undone.
- **Saving:** a project is a `.veditproj` file. It refers to your media; it
  doesn't copy them. VEdit asks before closing or quitting with unsaved changes,
  and keeps a recovery copy every 20 seconds.

## 4. Moving around the timeline

- **Moving the playhead:**
  - click or drag in the ruler or the timeline;
  - **←/→** step one frame, **⇧←/⇧→** jump one second;
  - **Home** and **End** go to the start and the end.
- **Playing:** **Space** plays and pauses.
- **Shuttle (J/K/L):**
  - **L** plays forwards and **J** backwards;
  - press the same key again for 2×, 4× or 8×;
  - **K** stops.
- **Zoom:** the slider above the timeline zooms in; **Fit** shows everything.
  While zoomed in, the timeline scrolls along during playback.
- **Snapping:** dragged edges, items and the playhead snap to the nearest
  useful point within a few pixels: clip edges, in and out marks, markers,
  chapters, other items, the playhead and the beats of the music. A yellow line
  shows the point. **View › Snapping** (N) turns snapping on and off.
- **Markers:** **M** pins a marker at the playhead. **⌥←** and **⌥→** jump to
  the previous and next marker.

---

# Part 2: Features

## 5. Bringing in media

**Supported files:**

- movies: QuickTime (`.mov`) and MPEG-4 (`.mp4`, `.m4v`);
- pictures: JPEG, PNG, HEIC, TIFF and the other formats macOS reads;
- music and voice-overs: any audio file macOS plays (`.m4a`, `.mp3`, `.wav`,
  `.aiff`, …), or the sound of a movie;
- colour looks: 3D lookup tables (`.cube`).

| To… | Do this |
| --- | --- |
| Start a new timeline from files | **File › Open…** (⌘O), or drop files on the empty window. Several files are joined in the order you pick them. |
| Add clips to the end | **File › Add Clips…** (⌘I), or the **+ Add Clips…** button. |
| Insert a clip between two others | Drag it from the media bin or Finder onto the clips. A blue line shows where it goes. |
| Collect files without using them yet | **File › Import Media to Bin…** (⇧⌘I), or drop them on the media bin. |

A picture becomes a 5-second clip. Trim it to make it longer or shorter, or set
its **Photo length** in the **Video** tab.

**Media bin.** Right-click a file in the bin to:

- insert it at the playhead or append it to the timeline;
- add it as an overlay or a voice-over at the playhead;
- show it in Finder;
- remove it from the bin.

A double-click appends the file to the timeline, and a check mark shows files
that are in use. The bin is saved with the project.

## 6. Editing clips

### Selecting

- Click a clip to select it; the inspector then shows its settings.
- **⌘-click** adds a clip to the selection or takes it out.
- **⇧-click** selects every clip between the selected one and the one you click.
- **Edit › Select All Clips** (⌥⌘A) selects all clips.

**Delete** (⌫), **Move Left/Right** (⌥⌘←/→), dragging and pasting settings act
on all selected clips.

### Changing several clips at once

With several clips selected, a change in the **Video** tab, or to the clip's
sound in the **Audio** tab, applies to all of them in one undo step. For example,
select a row of photos and choose a transition or a **Pan & Zoom** preset.

- The inspector shows the values of the clip you clicked last. A menu says
  **Mixed** when the clips differ.
- Only the setting you change is applied; the clips' other settings stay.
- The last clip on the timeline gets no transition, as nothing follows it.
- **Photo length** sets how long each selected photo is shown; movies in the
  selection stay as they are. Drag for up to 20 seconds, or type up to 600. If
  the photos differ, **Use … for All** gives them the length shown.
- If only some of the clips pan and zoom, turn **Pan and zoom** on for all of
  them first. Those that already move keep their movement.
- These act only on the clip you clicked last: keyframes, stabilization, blur,
  playing backwards, split edits and **Detach Audio**.

### Trimming

- Drag the handle at the start or end of a clip. While you drag, the preview
  shows the frame at the new edge.
- **Clip › Trim Start to Playhead** (⌥I) and **Trim End to Playhead** (⌥O) cut
  the clip under the playhead exactly there.
- **Reset Trim** (in the clip's context menu) brings back the whole clip.

### Splitting, duplicating, reordering

- **Clip › Split at Playhead** (⌘B) cuts a clip into two clips that keep its
  settings.
- **Split at Scene Cuts** (context menu) finds the cuts inside a clip that was
  already edited elsewhere, and splits it at each of them.
- **Split Selected Clips at Beats** (Clip menu or music row) cuts on the music's
  beats. See [Music and beats](#11-music-and-beats).
- **Duplicate** (⌘D) puts a copy right after the clip.
- **Reordering:** drag a clip to another place, or use **Move Left/Right**
  (⌥⌘←/→).

### Marks and ripple delete

1. Press **I** at the start of the part you don't want (Mark In).
2. Press **O** at its end (Mark Out). The range is highlighted, and its length is
   shown above the timeline.
3. Choose **Ripple Delete Marked Range** (⇧⌫).

The part is removed, even across several clips, and the gap closes. Titles,
overlays, subtitles and markers after it move along. **Clear Marks** (⌥X)
removes the marks.

### Freeze frames and playing backwards

- **Freeze Frame** (⌥F) holds the frame under the playhead for 2 seconds. Set
  how long under **Freeze length** in the Video tab. A freeze frame is silent.
- **Play Backwards** (Clip menu or context menu) plays a clip in reverse.
  - VEdit first writes a reversed copy, with a progress bar.
  - The clip is silent while it plays backwards.

### Copying settings

- **Edit › Copy Clip Settings** (⌥⌘C) takes the picture, sound, speed and
  transition settings of the selected clip.
- **Paste Clip Settings** (⌥⌘V) gives them to every selected clip.
- **Paste Some Clip Settings** pastes only the picture, the sound or the speed.
  The transition is pasted only with all settings.

## 7. Trim tools: ripple, roll, slip and slide

The buttons **Ripple · Roll · Slip · Slide** above the timeline (also under
**View › Trim Tool**) decide what dragging on the clips does:

| Tool | Drag | Effect | Total length |
| --- | --- | --- | --- |
| **Ripple** (default) | a trim handle | The clip gets shorter or longer; everything after it moves. Dragging a clip reorders. | changes |
| **Roll** | the handle between two clips | The cut moves: one clip gets longer, the other shorter by the same amount. | stays |
| **Slip** | a clip | The clip shows an earlier or later part of its file; its place and length stay. | stays |
| **Slide** | a clip | The clip moves between its neighbours; the one before gets longer and the one after shorter (or the other way round). | stays |

While you roll, slip or slide, the preview shows **two frames side by side**,
one from each side of the edit:

| Tool | Left frame | Right frame |
| --- | --- | --- |
| **Roll** | the outgoing clip's last frame | the incoming clip's first frame |
| **Slip** | the clip's first frame | the clip's last frame |
| **Slide** | the last frame of the clip before | the first frame of the clip after |

Roll, slip and slide need unused media beyond the clips' edges: a clip that
already uses its whole file can't be extended. They don't work on clips with a
speed ramp or on freeze frames, and slide needs a clip on both sides.

## 8. Picture

Select a clip and open the **Video** tab. With several clips selected, a change
applies to all of them: see
[Changing several clips at once](#changing-several-clips-at-once).

### Speed and transitions

- **Speed:**
  - **Constant** plays the clip from 0.25× to 4×; its sound follows.
  - **Ramp** changes the speed within the clip. Click the graph to add a point,
    drag it up or down, and double-click it to remove it. **Presets** offers
    slow motion in the middle, a fast middle, speeding up and slowing down.
- **Transition to next:**
  - **Cross Dissolve** or **Dip to Black**, with a duration;
  - the two clips overlap for that time, so the video gets shorter.
  - A small marker on the timeline shows the transition.

### Colour

- **Color Correction:** exposure, contrast, saturation, temperature and tint.
- **Look:** a preset (Black & White, Sepia, Vivid, …) with an **Intensity**, or
  a `.cube` lookup table you load (**LUT › Load…**). The LUT is stored inside the
  project.
- **Color Grading:**
  - three wheels: **Lift** (shadows), **Gamma** (midtones) and **Gain**
    (highlights). Drag the dot towards a colour to tint that range; the slider
    below a wheel makes the range darker or lighter. Double-click a wheel to
    reset it.
  - **Curve** bends the brightness of the whole picture (Master) or of one
    colour channel. Click to add a point, drag it, and double-click it to
    remove it.
- **Scopes** (⌥⌘S): measure the picture instead of judging it by eye. See
  [Reading the scopes](#reading-the-scopes) below.
- **Reset All Picture Settings** returns the clip to its original look.

### Reading the scopes

A screen can mislead you: its brightness, the room light and your eyes all
change how a picture looks. Scopes measure the picture itself.

- **Turning them on:** **View › Show Scopes** (⌥⌘S) shows them beside the
  preview. The picker at the top switches between the three scopes.
- **What they measure:** the frame in the preview, with all colour settings
  applied. They update about ten times a second while you play, scrub or move a
  slider, so you can watch a setting's effect as you change it.

#### Histogram: how much of the picture is dark, middle or bright

The histogram counts the pixels of each brightness:

- **Horizontal axis:** brightness, from black on the left to white on the right.
- **Height:** how many pixels have that brightness.

With **RGB** checked, it shows red, green and blue separately, overlapping;
where they overlap, the colours mix to white. With **RGB** unchecked, it shows
overall brightness only (luma).

| What you see | What it means | What to try |
| --- | --- | --- |
| A mountain spread from left to right | Well exposed, using the full range | Nothing needed |
| Everything bunched on the left | Too dark (underexposed) | Raise **Exposure**, or **Gain** in Color Grading |
| Everything bunched on the right | Too bright (overexposed) | Lower **Exposure** |
| A spike against the right edge | Highlights clip: pure white, no detail left (sky, lamps) | Lower **Exposure** or **Gain** until the spike shrinks |
| A spike against the left edge | Shadows crush: pure black, no detail | Raise **Lift**, or lower **Contrast** |
| Everything bunched in the middle, gaps at both ends | Flat, washed-out picture (fog, log footage) | Raise **Contrast**, or shape the **Curve** into an S |
| The red, green and blue curves don't line up | A colour cast (in a scene that should be neutral) | Adjust **Temperature** and **Tint** until they overlap more |

The histogram has no "correct" shape: a night scene belongs on the left, and a
snowfield on the right. Look for clipping at the edges and for unused range.

#### Waveform: brightness by position in the picture

The waveform shows brightness like the histogram, but keeps the left-to-right
layout of the picture:

- **Columns:** each column of the waveform is the same column of the picture.
- **Height:** brightness, from 0 % (black) at the bottom to 100 % (white) at
  the top, with lines at 25 %, 50 % and 75 %.
- **Glow:** brighter traces mean more pixels at that level.

The waveform tells you *where* a problem is. A bright window on the right side
of a room shows up as a trace near the top, on the right.

| What you see | What it means |
| --- | --- |
| Traces pressed flat against the 100 % line | Clipped highlights in that part of the picture |
| Traces pressed flat against the 0 % line | Crushed blacks there |
| Faces around 60–75 % | Typical, comfortable skin brightness |
| The same subject at different heights in two clips | The clips don't match: brightness jumps at the cut |

**Matching two clips:** put the playhead on the first clip and note where a
common element sits (a face, a white wall). Then move to the next clip and
adjust its **Exposure** and **Contrast** until that element sits at the same
height.

#### Vectorscope: which colours, and how strong

The vectorscope ignores brightness and shows only colour:

- **Distance from the centre:** saturation. Grey, white and black sit in the
  centre; vivid colours lie far out. The two rings mark distances.
- **Direction:** hue. The small boxes labelled **R** (red), **Y** (yellow),
  **G** (green), **C** (cyan), **B** (blue) and **M** (magenta) show where
  standard colour bars land, at 75 % strength.
- **Orange line:** the **skin-tone line**. Skin of every complexion falls near
  this line; only its distance from the centre differs.

| What you see | What it means | What to try |
| --- | --- | --- |
| A small blob around the centre | Muted, low-saturation picture | Raise **Saturation**, or use the **Vivid** look |
| Traces reaching beyond the colour boxes | Very strong colour that may look garish or bleed | Lower **Saturation** |
| The whole blob shifted towards one side (for example orange or blue) | A colour cast over the whole picture | **Temperature** moves it along blue–orange, **Tint** along green–magenta; aim to centre neutral areas |
| Faces off the skin-tone line | Skin looks too green, too red or too purple | Adjust **Tint**, or **Gamma** in Color Grading, until faces sit on the line |

**Checking skin tones:** choose a frame where a face fills much of the
picture. Its colours then form a clear streak in the vectorscope, and that
streak should point along the orange line.

#### A quick routine with the scopes

1. **Brightness first.** In the **histogram** or **waveform**, set **Exposure**
   so nothing important touches 0 % or 100 %, then **Contrast** to use the
   range.
2. **Then neutral colour.** In the **vectorscope**, use **Temperature** and
   **Tint** to bring white or grey areas to the centre.
3. **Then skin.** Check that faces lie along the skin-tone line.
4. **Then style.** Only now add a **Look**, **Color Grading** or **Saturation**.
   Use the scopes to check that the style doesn't clip highlights or push
   colours too far.
5. **Finally, match clips.** Compare clips of the same scene in the
   **waveform**, so brightness doesn't jump at the cuts.

### Picture keyframes (animated colour and zoom)

Picture keyframes change exposure, colour and framing over the length of a
clip, for example a picture that brightens or a slow push-in.

1. Move the playhead onto the clip, where the change should start.
2. Set the colour and, under **Keyframes**, the **Zoom** and position.
3. Click **Add Keyframe at Playhead**.
4. Move the playhead to where the change should end, change the values, and add
   another keyframe.

Between keyframes the picture changes smoothly. As long as keyframes exist,
moving a colour slider edits the keyframe at the playhead, or adds one there.
Keyframes appear as small diamonds on the clip. They stay with their pictures
when you trim or split. **Remove All** deletes them.

### Crop, orientation and framing

- **Crop & Orientation:** crop each edge, rotate in steps of 90°, and flip
  horizontally or vertically.
- **Framing:** **Fit (black bars)** or **Fill (crop edges)** for clips of
  another shape than the output.
- **Pan & Zoom (Ken Burns):** moves slowly from a **Start** framing to an
  **End** framing over the clip's length.
  - **Presets** zoom in or out, or pan in one direction.
  - **Ease in and out** starts and stops gently.
  - It works well on photos.

### Finish: denoise, sharpen, vignette

The **Finish** section reduces noise in dark or grainy footage, sharpens soft
pictures, and darkens the corners with a vignette.

### Fade

**Fade** fades the picture in from black and out to black.

### Blurring faces and regions

**Blur Faces & Regions** hides people and private details:

- **Blur faces** finds faces in every frame and blurs them.
- **Add Region** blurs a rectangle you place with position and size.
- **Style** chooses blur or pixelate; **Strength** sets how strong.
- **Track from Playhead** makes a region follow what it covers. See
  [Motion](#9-motion-stabilizing-and-tracking).

The same section exists for overlays.

## 9. Motion: stabilizing and tracking

All motion analysis uses Apple's Vision framework on your Mac. Long clips take a
while; a progress bar shows how far it has got.

### Stabilize shaky footage

1. Select the clip and open the **Video** tab.
2. Under **Stabilization**, click **Stabilize**. VEdit measures how the camera
   moved in every frame.
3. Adjust **Smoothing**:
   - a little smoothing keeps the intended camera moves and removes jitter;
   - a lot makes the shot look locked off.
4. Check the **Zoom** readout. To hide the moving edges, the picture is enlarged
   (up to 1.3×); more smoothing needs more zoom.

If you later trim the clip much longer, VEdit warns that the clip now uses more
than was measured. Click **Measure Again**. **Remove** turns stabilization off.
Overlays can be stabilized the same way in the **Overlays** tab.

### Make a blur region follow something

1. Add a region under **Blur Faces & Regions** and place it over the face, number
   plate or screen.
2. Put the playhead on a frame where the region covers it well.
3. Click **Track from Playhead**. VEdit follows the subject through the clip, and
   a scope icon marks the region as tracked.

**Stop Tracking** fixes the region in place again. Rotated or flipped clips
can't be tracked; remove the rotation, track, then rotate again if needed.

### Make a title or overlay follow a subject

1. Select the title (Text tab) or the overlay (Overlays tab).
2. Click **Follow Subject…**. The preview shows "Drag a box around the subject
   to follow".
3. Drag a box around the person or object.

VEdit tracks it, and the item keeps its distance to the subject as the subject
moves. **Pick Subject Again…** starts over; **Stop Following** keeps the item in
one place.

## 10. Sound

Open the **Audio** tab with a clip selected.

### Volume, mute, fades

- **Volume, Mute, Fade in, Fade out:** the waveform in the timeline shows the
  result.
- **Loudness:** the measured loudness of the clip, in LUFS.

### Volume keyframes

Volume keyframes change the volume within a clip or voice-over, for example to
dip a noisy moment or bring up a quiet remark.

1. Move the playhead and, under **Volume Keyframes**, click **Add Keyframe at
   Playhead**.
2. Set its level, then add more keyframes at other points. **Remove All**
   deletes them.
3. Fine-tune in the timeline: a yellow line over the waveform shows the volume,
   and you can drag its points up and down.

### Cleanup & EQ

**Cleanup & EQ** improves recorded speech. It works for clips, music and
voice-overs, during playback and in the export.

- **Enhance voice** sets everything at once.
- Or set it yourself:
  - **Low cut** removes rumble below 80 Hz;
  - three EQ bands raise or lower bass, voice range and treble;
  - **Noise reduction** lowers steady background noise between words;
  - **Compression** evens out loud and quiet parts.

### Loudness normalization

**Normalize loudness** makes all clips equally loud. Choose a **Target** for
where the video goes:

| Target | For |
| --- | --- |
| −14 LUFS | streaming platforms |
| −16 LUFS | online video, podcasts |
| −23 LUFS | broadcast |

### J- and L-cuts (split edits)

In a normal cut, picture and sound change at the same moment. A split edit
moves the sound cut away from the picture cut:

- **J-cut:** you hear the next clip before you see it, for example a voice that
  starts while the previous shot is still on screen.
- **L-cut:** the sound of a clip goes on under the next picture, for example a
  speaker who keeps talking over a cutaway.

There are two ways to set one:

- In the **Audio** tab, drag **Split edit** for the selected clip: left for a
  J-cut, right for an L-cut, by up to 3 seconds.
- Right-click the clip and choose **Split Edit to Next Clip**: a normal cut, or
  a J- or L-cut of 0.5, 1 or 2 seconds.

A yellow **J** or **L** badge at the cut shows the split edit; click it to edit
it. The clips need sound beyond the cut, and a cut with a transition can't have
a split edit.

### Detach Audio

**Detach Audio** (Clip menu, Audio tab or context menu) moves a clip's sound
into the voice-over row as its own item, named "… (sound)". The clip itself is
muted. Use it when the sound needs to be moved, trimmed or faded independently
of the picture.

## 11. Music and beats

### Background music

- **File › Add Music…** (⇧⌘M) puts one audio file under the whole video.
- In the **Audio** tab, under **Background Music**, set its volume and fades,
  and turn on **Loop until the video ends** if it is shorter than the video.
  Music is included in loudness normalization.
- Right-click the music row to loop, replace or remove it.

### Beats

VEdit finds the beat of the music by itself, in the background, a few seconds
after you add it.

- **Ticks:** the music row shows a tick on every beat, and a taller tick every
  fourth beat (the start of a bar in 4/4 time). Hover over the row to see the
  tempo in BPM.
- **Snapping:** cut edges, titles, markers and the playhead snap to the beats
  while snapping is on.
- **Split at beats:** select clips and choose **Clip › Split Selected Clips at
  Beats**, or the same item on the music row. Pick **Every Beat**, **Every 2nd
  Beat** or **Every 4th Beat**. The clips are cut on those beats in one step you
  can undo.
- **View › Show Beats** hides the ticks and stops snapping to beats.

Beat detection works best on music with a clear, steady rhythm. Rubato
classical music or ambient sound may have no detectable beat; then no ticks
appear.

## 12. Voice-overs and ducking

### Recording

1. Put the playhead where the narration should start.
2. Choose **Clip › Record Voice-over at Playhead** (⌥R). The video plays while
   you speak.
3. Choose the command again, or click **Stop** in the Audio tab.

Use headphones so the microphone doesn't record the video's sound. The first
recording asks for microphone permission. Recordings are kept in
**Movies › VEdit › Voice-overs**.

### Using an existing file

Click **Add Audio File at Playhead…** in the Audio tab.

### Editing

- Drag a voice-over in its row to move it, and drag its ends to trim it.
- Set its volume, fades, cleanup and volume keyframes in the Audio tab.

### Ducking

**Ducking** lowers the music while a voice-over speaks, and brings it back
afterwards.

- **Amount** sets how far the music goes down; **Ramp** sets how gradually.
- **Also lower the clips' own sound** ducks clip and overlay sound too.
- Detached clip sound doesn't trigger ducking.

## 13. Titles and graphics

### Adding and placing titles

- **Clip › Add Title at Playhead** (⌘T) adds a title.
- In the **Text** tab, type the text and set:
  - **Position**, size and **Color**;
  - an optional **Background box**;
  - **Timing** (start, duration) and fades.
- In the titles row, drag a title to move it, or drag its ends to change when it
  starts and stops.

### Templates, styles and animation

| Setting | Options |
| --- | --- |
| **Template › Apply** | Lower third (name and role), banner, big centred title, caption at the bottom, typewriter text: a ready-made combination of the settings below. |
| **Style** | Plain text; **lower third** (box with a coloured accent bar, for names); **banner** (full-width strip). |
| **Second line** | A smaller line below, for a job title or place. |
| **Animation** | Fade, slide up, slide in from the left, pop in, or typewriter (letter by letter). |
| **Accent colour** | The colour of the lower-third bar and the banner. |

### Shapes

**Clip › Add Shape at Playhead** (or **Add Shape** in the Text tab) adds a
**rectangle**, **rounded rectangle**, **ellipse** or **arrow**. Set its colour,
size, outline width or **Filled**, and **Rotation**. Use shapes to point at
something or to frame it. Shapes can follow a subject like titles do (see
[Motion](#9-motion-stabilizing-and-tracking)).

## 14. Overlays and picture-in-picture

**Clip › Add Overlay at Playhead…** (⇧⌘O) puts a picture or movie over the main
video: a logo, a watermark or a second camera. PNG transparency is kept.

In the **Overlays** tab:

- **Placement:** corner presets, or exact position and size; **Opacity**; a
  **White frame**; fades.
- **Sound:** **Play overlay sound** for movie overlays.
- **Stacking:** **Bring Forward** and **Send Backward** when overlays overlap.
- **Animation:** **Add Keyframe at Playhead** records position, size and
  opacity. With two or more keyframes the overlay moves smoothly between them.
  Keyframes are yellow diamonds in the overlay row.
- **Green Screen:** removes a green or blue background.
  - **Tolerance** sets how much of the colour is removed;
  - **Softness** smooths the edges;
  - **Spill removal** takes the green tint off hair and edges.
- **Remove the background behind people:** keeps only the people, without a
  green screen.
- **Stabilization**, **Blur Faces & Regions** and **Follow Subject…** work as
  for clips.

In the overlay row, drag an overlay to move it and drag its ends to trim it.

## 15. Subtitles and chapters

### Subtitles

- **Adding them by hand:** **Clip › Add Subtitle at Playhead** (⌥T). Type the
  text. Set its timing, or use **Start at Playhead** and **End at Playhead**
  while the video plays. Adding a subtitle while another is showing ends that
  one there.
- **From speech:** **More › Subtitles from Speech…** listens to the clips and
  voice-overs (not the music) and writes subtitles in lines of readable length.
  Pick the **Language** and click **Create Subtitles**.
  - Recognition runs on your Mac.
  - The first time a language is used, macOS needs to download its speech
    model. VEdit asks first: **Download Speech Model** is the only network
    access in VEdit.
- **SRT files:** **More › Import SRT…** and **Export SRT…** exchange subtitles
  with other programs.
- **Two ways to show them:**
  - **Draw subtitles into the picture** burns them into the video. Everyone
    sees them, and they look the same everywhere.
  - Otherwise the export can add a **subtitle track** that viewers switch on
    and off in their player.

### Chapters

- **Clip › Add Chapter Marker** (⌥M) starts a chapter at the playhead.
- Rename chapters in the Subtitles tab, and drag their green flags along the
  ruler.
- The exported movie lists the chapters in players such as QuickTime Player;
  the first chapter always starts at the beginning.

## 16. Markers

Markers are notes for yourself, such as "check the sound here" or "logo goes
here". They are never exported; for navigation in the finished movie, use
chapters.

- **M** adds a marker at the playhead (Clip › Add Marker).
- **Double-click** its pin on the ruler to write a note and choose a colour.
- **Drag** the pin to move the marker; **click** it to jump there.
- **Right-click** the pin to edit the note or colour, remove the marker, or
  remove all markers.
- **⌥←** and **⌥→** jump to the previous and next marker.

Markers move with the pictures when you trim or ripple delete, and are saved
with the project.

## 17. Projects

- **Saving and opening:**
  - **File › Save Project** (⌘S) and **Save Project As…** (⇧⌘S) write a
    `.veditproj` file.
  - **File › Open…** (⌘O), a double-click in Finder, or **File › Open Recent**
    open it again.
  - **New Project** (⌘N) starts over.
- **Unsaved changes:** VEdit asks before closing the window, quitting or opening
  another project.
- **Moving projects:** media is referenced by its full path and by its path
  relative to the project file. A folder with the project and its media can be
  moved or copied to another Mac. A file that can't be found is also looked for
  next to the project. Media that stays missing is left out and listed in a
  message.
- **Newer projects:** VEdit opens projects from older versions, but not those in
  a newer format. Update VEdit to open them.
- **Autosave and recovery:** while there are unsaved changes, VEdit keeps a
  copy every 20 seconds. If VEdit stops unexpectedly, it offers to recover the
  changes on the next start.
- **What a project stores:** all edit decisions: clips and trims, picture and
  sound settings, keyframes, stabilization and tracking data, titles, shapes,
  overlays, music, voice-overs, subtitles, chapters, markers, the media bin, and
  the output size and frame rate. LUTs are embedded.

## 18. Exporting

**File › Export…** (⌘E) opens the export sheet:

- **Size and Frame rate:** default to the largest clip (**Automatic**).
- **Encoding:**
  - **Original quality** copies the video without re-encoding. It is offered
    only when all clips already match the output and no picture or sound setting
    is changed.
  - **H.264** plays everywhere.
  - **HEVC** makes smaller files on newer devices.
  - **ProRes 422** makes large files for further editing (`.mov` only).
- **File type:** `.mov` or `.mp4`.
- **Include:** a subtitle track and chapters, when the project has them.

The sheet shows the progress. **Stop Export** cancels and removes the partial
file, and **Show in Finder** reveals the finished movie.

If you replace an existing file, it stays as it is until the export has
succeeded. That needs room on the disk for both. Files used in the project can't
be overwritten; choose another name.

**Single frames and GIFs:**

- **File › Export Current Frame…** (⇧⌘E) saves the frame at the playhead as
  PNG, JPEG, HEIC or TIFF, at full output size with titles and overlays.
- **File › Export Animated GIF…** (⌥⌘E) turns the **Marked range** or the
  **Whole video** into a GIF. Choose **Width**, **Frame rate** and **Loop
  forever**.

---

# Part 3: Use cases

## 19. Step-by-step use cases

Each use case lists the steps in order. Menu commands are given with their
shortcuts where they have one.

### 19.1 Join holiday clips into one movie with music

**Goal:** several phone videos and photos become one movie with music, shared
online.

1. **File › Open…** (⌘O) and select all clips and photos in the order you want.
   Fix the order later by dragging clips, or with ⌥⌘← and ⌥⌘→.
2. Trim boring starts and ends: drag the clip handles, or put the playhead on
   the first good frame and press ⌥I, and on the last one and press ⌥O.
3. Select the photos (⌘-click), open the **Video** tab, turn on **Pan and zoom**
   and pick a preset so they don't sit still.
4. Select all clips (⌥⌘A), choose **Cross Dissolve** under **Transition to
   next**, and set 0.5–1 s. Every clip gets the transition.
5. **File › Add Music…** (⇧⌘M). In the Audio tab, turn on **Loop until the video
   ends**, and set a fade out of 2–3 s.
6. Turn on **Normalize loudness** with target **−14 LUFS** so clips and music
   are balanced.
7. **File › Save Project** (⌘S).
8. **File › Export…** (⌘E): **H.264**, **.mp4**, automatic size.

### 19.2 Cut out a mistake in the middle of a recording

**Goal:** remove a cough, a wrong sentence or a pause, and close the gap.

1. Play to just before the mistake and press **K** to stop.
2. Step with **←/→** to the exact frame and press **I**.
3. Go to the end of the mistake and press **O**. Check the highlighted range.
4. Choose **Ripple Delete Marked Range** (⇧⌫). The gap closes, and titles and
   subtitles after it move along.
5. If the jump is visible, put a short **Cross Dissolve** (0.2–0.3 s) on the
   clip before the cut. The ripple delete split the recording into two clips
   there.

### 19.3 Make a montage cut to the beat

**Goal:** the picture changes in time with the music.

1. Add the clips (⌘O) and the music (⇧⌘M). Wait a few seconds until beat ticks
   appear in the music row. Hover over it to see the tempo.
2. Select the clips you want to cut up (⌥⌘A for all).
3. Choose **Clip › Split Selected Clips at Beats › Every 4th Beat**. That is one
   cut per bar; use **Every 2nd Beat** for a faster pace.
4. Delete the pieces you don't want (select them, ⌫). The rest closes up.
5. To adjust a cut without losing the rhythm, choose **Roll** above the timeline
   and drag the handle between two clips. It snaps to the next beat tick, and
   the total length stays the same.
6. To show a better moment of a clip in the same slot, choose **Slip** and drag
   the clip. Watch the two-up preview of its first and last frame.
7. Switch back to **Ripple** for normal editing.

### 19.4 Steady shaky handheld footage

1. Select the shaky clip and open the **Video** tab.
2. Under **Stabilization**, click **Stabilize** and wait for the measurement.
3. Play the clip. If it still wobbles, raise **Smoothing**. If it looks
   unnaturally locked or the **Zoom** readout climbs too high, lower it.
4. If the edges of the picture get soft from the zoom, add a little **Sharpen**
   under **Finish**.
5. After trimming the clip much longer, click **Measure Again** when the warning
   appears.

### 19.5 Blur a face or number plate that moves

1. Select the clip. In **Blur Faces & Regions**, click **Add Region**.
2. Move the playhead to a frame where the subject is clearly visible. Set the
   region's position and size so it covers the subject with a little margin.
3. Click **Track from Playhead**. VEdit follows the subject through the clip.
4. Play it back. If the region loses the subject, move the playhead to where it
   went wrong, reposition the region, and track again.
5. Choose **Style** (blur or pixelate) and **Strength**.

For all faces in a clip, simply turn on **Blur faces**: faces are found in every
frame.

### 19.6 Put a name on an interviewee (lower third)

1. Put the playhead where the person starts speaking and press ⌘T.
2. In the **Text** tab, choose **Template › Apply › Lower third (name and
   role)**.
3. Type the name, and the role in **Second line**.
4. Pick an **Accent** colour that matches your branding.
5. Set **Animation** to **Slide in from the left** and the duration to about
   5 seconds.
6. For the next speaker, add a new title there (⌘T) and apply the template
   again.

### 19.7 Make a recorded voice clear and evenly loud

1. Select the clip (or the voice-over) and open the **Audio** tab.
2. Under **Cleanup & EQ**, turn on **Enhance voice**. If a hum or rumble remains,
   check **Low cut**; for a hissy room, raise **Noise reduction**.
3. Under **Loudness Normalization**, turn on **Normalize loudness** with target
   **−16 LUFS** (online video, podcasts).
4. If one sentence is still too quiet, add two **Volume Keyframes** around it and
   raise the level between them, or drag the yellow line up in the waveform.

### 19.8 Narrated slideshow from photos

1. **File › Open…** and select the photos. Each becomes a 5-second clip. To
   change that, select all (⌥⌘A) and set **Photo length** in the **Video** tab;
   trim single photos longer where the narration needs it.
2. Select all (⌥⌘A). In the **Video** tab, turn on **Pan and zoom**, pick a
   preset with **Ease in and out**, and choose a **Transition to next**. Then
   select a few photos and vary the direction.
3. Add music (⇧⌘M) with **Loop until the video ends**.
4. Put on headphones, move the playhead to the start, and press **⌥R**. Speak
   while it plays, then press **⌥R** again.
5. Under **Ducking**, set **Amount** so the music drops clearly under your voice.
6. Add a title at the start (⌘T, **Template › Apply › Big centred title**) and
   a **Dip to Black** transition on the last photo.

### 19.9 Subtitles for social media and for accessibility

**Burnt-in subtitles** (social media, where videos autoplay without sound):

1. In the **Subtitles** tab, choose **More › Subtitles from Speech…**, pick the
   language, and click **Create Subtitles**. The first time, allow the speech
   model download.
2. Read through and correct the text. Use **Start at Playhead** and **End at
   Playhead** to fix timing.
3. Turn on **Draw subtitles into the picture**, then export.

**Switchable subtitles** (accessibility, YouTube, players):

1. Create or import the subtitles as above, but leave **Draw subtitles into the
   picture** off.
2. In the export sheet, check the subtitle track under **Include**.
3. Optionally use **Export SRT…** to upload the subtitles separately.

### 19.10 Smooth an interview edit with J- and L-cuts

**Goal:** cuts between two speakers, or from a speaker to a cutaway, feel
natural.

1. Edit the clips in order with normal cuts first.
2. **L-cut** (keep hearing the speaker over a cutaway): right-click the
   speaker's clip and choose **Split Edit to Next Clip › Sound Goes On 1.0 s
   (L-cut)**.
3. **J-cut** (hear the next speaker before the cut to them): right-click the clip
   before and choose **Next Sound Starts 1.0 s Early (J-cut)**.
4. Fine-tune with the **Split edit** slider in the Audio tab. The yellow **J/L**
   badge on the cut shows the setting.
5. If a cutaway's own sound disturbs, mute it in the Audio tab, or use **Detach
   Audio** on the speaker's clip to move and trim the speech freely.

### 19.11 Tutorial or reaction video with picture-in-picture

1. Open the screen recording or main video (⌘O).
2. Move the playhead to the start and choose **Add Overlay at Playhead…** (⇧⌘O)
   with the camera recording of yourself.
3. In the **Overlays** tab, choose a corner preset and size, and add a **White
   frame**.
4. If you filmed in front of a green screen, turn on **Green Screen** and adjust
   **Tolerance** and **Spill removal**. Without a green screen, try **Remove the
   background behind people**.
5. Turn on **Play overlay sound** if your voice is in the camera recording, and
   mute the main clip if needed.
6. To move the camera picture out of the way in a later scene, add an overlay
   keyframe before and after the move (**Add Keyframe at Playhead**).

### 19.12 Point at something that moves

1. **Clip › Add Shape at Playhead › Arrow**, or an ellipse to circle it.
2. In the **Text** tab, set the colour, size and **Rotation** so it points at the
   subject.
3. Click **Follow Subject…** and drag a box around the subject in the preview.
4. Play it back: the arrow keeps pointing as the subject moves. Trim the shape in
   the titles row to show it only as long as needed.

### 19.13 Sunrise effect: picture gets brighter over a shot

1. Select the clip, move the playhead to its start.
2. In the Video tab, lower **Exposure** (for example −1.5) and click **Add
   Keyframe at Playhead** under **Keyframes**.
3. Move the playhead near the end, set **Exposure** back to 0, maybe warmer
   **Temperature**, and add a second keyframe.
4. Optionally add **Zoom** 1.2 on the second keyframe for a slow push-in.

### 19.14 Thumbnail image and a GIF of the best moment

1. Find the frame and choose **File › Export Current Frame…** (⇧⌘E), then pick
   PNG or JPEG. Titles and overlays are included, so add a big title first if
   you want one on the thumbnail.
2. For a GIF, mark the moment with **I** and **O**, choose **File › Export
   Animated GIF…** (⌥⌘E), choose **Marked range**, a **Width** of about 480
   pixels and 15 fps.

### 19.15 Long video with chapters for YouTube or players

1. Play through and press **M** at every topic change. Double-click each marker
   to note the topic; this is your working list.
2. Go to each marker (**⌥→**) and press **⌥M** to add a chapter there. Rename
   the chapters in the Subtitles tab.
3. Export with **Chapters** checked under **Include**. QuickTime Player and other
   players then show the chapter list.
4. For YouTube, which reads chapters from the description, copy the chapter
   times and titles from the Subtitles tab into the description.

### 19.16 Change a cut without changing the video's length

**Goal:** the video must stay exactly as long as it is, for example because it
is timed to music or a slot.

- **Move a cut point:** choose **Roll** and drag the handle between the two
  clips.
- **Use a different part of a clip:** choose **Slip** and drag the clip.
- **Move a clip earlier or later:** choose **Slide** and drag the clip between
  its neighbours.

In each case the two-up preview shows both sides of the edit, and the total
length in the timeline header doesn't change.

### 19.17 Move a project to another Mac, or recover after a crash

**Moving a project:**

1. Put the `.veditproj` file and all media in one folder (subfolders are fine).
2. Copy the folder to the other Mac and open the project. VEdit finds the media
   by their relative paths.

**After a crash:** start VEdit again. It offers to recover the unsaved changes:

- **Recover** restores them;
- **Discard** throws them away.

If VEdit stopped unexpectedly more than once, it offers the newest changes first,
then the older ones if you discard those. After you recover one, the others are
offered at the next start.

---

# Reference

## 20. Keyboard shortcuts

Shortcuts without ⌘ (Space, arrows, I, O, J, K, L, M, N, ⌫ and the ⌥ keys) go
to a text field instead while you type in one.

| Keys | Action |
| --- | --- |
| ⌘N / ⌘O | New project / open |
| ⌘S / ⇧⌘S | Save / save as |
| ⌘I / ⇧⌘I | Add clips / import media into the bin |
| ⇧⌘M | Add or replace background music |
| ⌘E / ⇧⌘E / ⌥⌘E | Export / export current frame / export animated GIF |
| ⌘Z / ⇧⌘Z | Undo / redo |
| ⌥⌘A | Select all clips |
| ⌥⌘C / ⌥⌘V | Copy / paste clip settings |
| Space | Play or pause |
| J / K / L | Shuttle backwards / stop / forwards (again for faster) |
| ← / → | Previous / next frame |
| ⇧← / ⇧→ | Back / forward 1 second |
| Home / End | Go to start / end |
| ⌥I / ⌥O | Trim start / end to playhead |
| ⌘B | Split at playhead |
| ⌘D | Duplicate the selected clip |
| ⌥F | Freeze frame |
| I / O / ⌥X | Mark in / mark out / clear marks |
| ⇧⌫ | Ripple delete the marked range |
| ⌥⌘← / ⌥⌘→ | Move the selected clips left / right |
| M | Add a marker at the playhead |
| ⌥← / ⌥→ | Go to the previous / next marker |
| ⌘T | Add a title at the playhead |
| ⇧⌘O | Add an overlay at the playhead |
| ⌥T | Add a subtitle at the playhead |
| ⌥M | Add a chapter marker at the playhead |
| ⌥R | Start or stop recording a voice-over |
| ⌫ | Remove the selected title, overlay, subtitle, voice-over or clip |
| N | Snapping on or off |
| ⌥⌘I / ⌥⌘S / ⌥⌘B | Show or hide the inspector / scopes / media bin |
| ⌘? | VEdit Help |

## 21. Troubleshooting and limits

| Problem | What to do |
| --- | --- |
| A file can't be added | VEdit reads what macOS's AVFoundation reads. Convert AVI, MKV or WebM to `.mp4` or `.mov` first. |
| **Original quality** isn't offered | A picture or sound setting is changed, or the clips differ in format. Choose H.264 or HEVC. |
| Export fails | ProRes needs the `.mov` file type. Check free disk space. |
| No beat ticks appear | Wait a few seconds after adding music. Music without a steady rhythm may have no detectable beat. Check **View › Show Beats**. |
| Roll, slip or slide does nothing | The clip has no unused media beyond its edge, has a speed ramp, or is a freeze frame. Slide needs clips on both sides. |
| J/L-cut has no effect | The cut has a transition, or the media has no sound beyond the cut. The Audio tab explains which. |
| Tracking loses the subject | Start tracking on a clear frame, make the box fit the subject snugly, and track again from where it was lost. |
| Stabilized picture zooms in too much | Lower **Smoothing**. |
| Subtitles from Speech isn't offered for a language | Only the languages macOS supports for speech recognition are listed. The model download needs the network once. |
| Microphone doesn't record | Allow VEdit under **System Settings › Privacy & Security › Microphone**. |
| Disk space | Pictures and reversed clips are converted into cached movies in `~/Library/Caches/VEdit`. You can delete this folder while VEdit isn't running. |

**Limits:**

- **Clip with a speed ramp:** no roll, slip, slide or split edit.
- **Freeze frame:** silent; no roll, slip, slide or split edit.
- **Clip played backwards:** silent; no split edit.
- **Markers:** editor-only, never exported.
- **One music track:** use voice-overs or detached sound for more audio.
- **Builds:** the release builds made on an Intel Mac are Intel-only. Apple
  silicon Macs run them through Rosetta.

Version, source code and issue tracker: **VEdit › About VEdit** and
<https://github.com/stbraun/vedit>.
