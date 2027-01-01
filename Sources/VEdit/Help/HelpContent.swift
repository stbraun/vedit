// Text of the Help window (Help > VEdit Help, ⌘?). Inline Markdown per paragraph.
// Keep it in step with the app: menus in VEditApp.swift, the inspectors in Views/,
// the timeline's context menus in TimelineView.swift.

import Foundation

enum HelpTopic: String, CaseIterable, Identifiable, Hashable {
    case gettingStarted, timeline, editing, video, audio, titlesAndOverlays, subtitles, projects, exporting,
         shortcuts, troubleshooting

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gettingStarted: "Getting Started"
        case .timeline: "The Timeline"
        case .editing: "Trimming, Splitting and Arranging"
        case .video: "Picture: Colour, Crop, Speed, Transitions"
        case .audio: "Sound and Music"
        case .titlesAndOverlays: "Titles and Overlays"
        case .subtitles: "Subtitles and Chapters"
        case .projects: "Saving Projects"
        case .exporting: "Exporting"
        case .shortcuts: "Keyboard Shortcuts"
        case .troubleshooting: "Troubleshooting"
        }
    }

    var symbol: String {
        switch self {
        case .gettingStarted: "star"
        case .timeline: "film.stack"
        case .editing: "scissors"
        case .video: "camera.filters"
        case .audio: "speaker.wave.2"
        case .titlesAndOverlays: "textformat"
        case .subtitles: "captions.bubble"
        case .projects: "doc"
        case .exporting: "square.and.arrow.up"
        case .shortcuts: "keyboard"
        case .troubleshooting: "wrench.and.screwdriver"
        }
    }

    /// True when `query` is empty or occurs in the title or text (case and diacritics ignored).
    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if title.range(of: query, options: options) != nil { return true }
        if self == .shortcuts, HelpContent.shortcuts.contains(where: { group in
            group.entries.contains { $0.action.range(of: query, options: options) != nil }
        }) { return true }
        return sections.contains { section in
            (section.heading?.range(of: query, options: options) != nil)
                || section.paragraphs.contains { $0.range(of: query, options: options) != nil }
        }
    }

    var sections: [HelpSection] {
        switch self {
        case .gettingStarted: [
            HelpSection(nil, [
                "VEdit is a video editor that runs entirely on your Mac. It joins movies and still pictures into one video, trims and splits them, corrects colour and sound, and adds titles, overlays and background music. Nothing is uploaded anywhere.",
                "VEdit never changes your files. Every edit is a setting in the project; a new movie file is only written when you export.",
            ]),
            HelpSection("First steps", [
                "1. Choose **File › Open…** (⌘O), or drop movies or pictures on the window. Several files are joined in the order you choose them.",
                "2. Press **Space** to play. Click or drag in the timeline to move the playhead.",
                "3. Add more clips with **File › Add Clips…** (⌘I) or the **+** button above the timeline.",
                "4. Drag the handles at the ends of a clip to trim it. Select a clip and open the inspector (⌥⌘I) for picture and sound settings.",
                "5. Choose **File › Export…** (⌘E) to write the finished video.",
            ]),
            HelpSection("Supported files", [
                "Movies: QuickTime (.mov) and MPEG-4 (.mp4, .m4v). Pictures: JPEG, PNG, HEIC, TIFF and the other image types macOS reads. A picture becomes a clip of 5 seconds; trim it to make it longer or shorter, or set its **Photo length** in the Video tab (for all selected photos at once).",
                "Background music: any audio file macOS plays (.m4a, .mp3, .wav, .aiff, …), or the sound of a movie.",
                "Colour looks: 3D lookup tables in the .cube format.",
            ]),
        ]
        case .timeline: [
            HelpSection(nil, [
                "The timeline shows the joined video from left to right, with a time ruler, the clips with thumbnails and waveforms, and rows for titles, overlays, voice-overs, subtitles and background music. Chapter markers are green flags on the ruler; your own markers are coloured pins.",
                "Click or drag anywhere in the timeline to move the playhead; the preview follows. The slider above it zooms; **Fit** shows the whole video.",
                "Click a clip to select it: the inspector then shows its settings. Right-click a clip, title or overlay for a menu of what you can do with it.",
            ]),
            HelpSection("Snapping", [
                "While you drag a clip edge, a title, overlay, voice-over, subtitle, chapter or marker, or the playhead, it snaps to nearby clip edges, marks, markers, the playhead, the edges of other items and the beats of the music. A yellow line shows where. **View › Snapping** (N) turns it off and on.",
            ]),
            HelpSection("Markers", [
                "**Clip › Add Marker** (M) pins a marker to the playhead's position: a reminder for yourself, never exported. Double-click its pin on the ruler to write a note and choose its colour; drag it to move it; right-click it to remove it. **Go to Previous Marker** (⌥←) and **Go to Next Marker** (⌥→) jump between them. Markers move along with the pictures when you trim or delete, and are saved with the project.",
            ]),
            HelpSection("Beats", [
                "VEdit finds the beats of the background music on its own. They are ticks in the music row (a taller one every fourth beat) and the tempo is shown when you hover over it. Cuts, titles and the playhead snap to them. **View › Show Beats** hides them.",
                "**Clip › Split Selected Clips at Beats** cuts the selected clips on every beat, every second beat or every fourth beat, in one step you can undo, so the pictures change with the music.",
            ]),
            HelpSection("Selecting several clips", [
                "⌘-click clips to add them to the selection or take them out; ⇧-click selects every clip between the selected one and the one you click. **Edit › Select All Clips** (⌥⌘A) selects all. Drag one of the selected clips to move them together; **Move Left**, **Move Right** and **Delete** act on all of them. The inspector shows the clip you clicked last.",
                "Settings you change in the **Video** tab, and the clip's sound in the **Audio** tab, apply to all selected clips in one step you can undo. So you can select a row of photos and choose a transition or a **Pan & Zoom** preset for all of them. Only the setting you change is applied; the others stay as they are. A menu says **Mixed** when the clips differ. Keyframes, stabilization, blur, playing backwards, split edits and detaching sound act only on the clip you clicked last.",
            ]),
            HelpSection("Media bin", [
                "**View › Show Media Bin** (⌥⌘B) lists every file in the project, with a thumbnail, even when it is no longer on the timeline. Add files with **File › Import Media to Bin…** (⇧⌘I), the **+** button, or by dropping them on the bin. A check mark shows media that is in use.",
                "Drag a movie or picture from the bin onto the clips to insert it at the nearest clip edge (a blue line shows where); a double-click appends it. Right-click an item to insert it at the playhead, add it as an overlay, music or voice-over, show it in Finder, or remove it from the bin. The bin is saved with the project.",
            ]),
            HelpSection("Output size", [
                "The video is as large as the largest clip, at its frame rate. Other clips are fitted into that frame (or fill it, cropping the edges; see **Framing** in the Video inspector). Change size and frame rate in the Export sheet.",
            ]),
        ]
        case .editing: [
            HelpSection("Trimming", [
                "Drag the handle at the start or end of a clip to cut off its beginning or end. While you drag, the preview shows the frame at the new edge.",
                "**Clip › Trim Start to Playhead** (⌥I) and **Trim End to Playhead** (⌥O) cut the clip under the playhead exactly there. **Reset Trim** brings the whole clip back.",
            ]),
            HelpSection("Ripple, roll, slip and slide", [
                "The buttons above the timeline choose what dragging on the clips does. **Ripple**, the usual tool, trims with the handles and moves what follows; dragging a clip reorders.",
                "**Roll** moves a cut: drag the handle between two clips, and one gets longer while the other gets shorter. Nothing else moves.",
                "**Slip** keeps a clip's place and length but shows an earlier or later part of its media: drag the clip.",
                "**Slide** moves a clip between its neighbours: the clip before it gets longer and the one after it shorter (or the other way round), so the total length stays.",
                "While you roll, slip or slide, the preview shows two frames side by side: both sides of the edit. These tools need media to spare beyond the clips' ends, and they leave clips with a speed ramp and freeze frames alone. **View › Trim Tool** chooses the tool too.",
            ]),
            HelpSection("Splitting and duplicating", [
                "**Clip › Split at Playhead** (⌘B) cuts the clip under the playhead into two clips that keep its settings.",
                "**Clip › Split at Scene Cuts** finds the cuts inside the selected clip (where the picture changes abruptly) and splits it there, in one step you can undo. Use it on a movie that was already edited elsewhere.",
                "**Duplicate** (⌘D) puts a copy of the selected clip right after it.",
            ]),
            HelpSection("Freeze frames and playing backwards", [
                "**Clip › Freeze Frame** (⌥F) holds the frame under the playhead for 2 seconds: the clip is split there and the still frame put in between. Set how long it is held in the Video tab. A freeze frame is silent.",
                "**Clip › Play Backwards** plays the selected clip in reverse. VEdit first writes a reversed copy of the movie (to ~/Library/Caches/VEdit), with a progress bar; the clip is silent while it plays backwards. Choose the command again to play it forwards.",
            ]),
            HelpSection("Marking and ripple delete", [
                "Press **I** for Mark In and **O** for Mark Out at the playhead. The marked range is highlighted in the timeline and its length is shown above it.",
                "**Ripple Delete Marked Range** (⇧⌫) removes the marked part, even across several clips, and closes the gap. Titles and overlays after it move along. **Clear Marks** (⌥X) removes the marks.",
            ]),
            HelpSection("Arranging", [
                "**Move Left** (⌥⌘←) and **Move Right** (⌥⌘→) change the order of the selected clips. **Delete** (⌫) removes them from the timeline.",
                "Every change can be undone with ⌘Z and redone with ⇧⌘Z.",
            ]),
            HelpSection("Copying settings between clips", [
                "**Edit › Copy Clip Settings** (⌥⌘C) takes the picture, sound, speed and transition settings of the selected clip. **Paste Clip Settings** (⌥⌘V) gives them to every selected clip; **Paste Some Clip Settings** pastes only the picture, the sound or the speed. The clips' context menu has the same commands.",
            ]),
            HelpSection("Shuttle (J, K, L)", [
                "**L** plays forwards and **J** backwards; press the same key again to go faster (2×, 4×, 8×), the other key to slow down and turn around. **K** stops. The speed is shown next to the time.",
            ]),
        ]
        case .video: [
            HelpSection(nil, [
                "Select a clip and open the **Video** tab of the inspector (⌥⌘I). With several clips selected, a change applies to all of them (see **Selecting several clips**).",
                "For an exact setting, click the number next to a slider and type a new one: Return, Tab or a click elsewhere applies it, Esc cancels. Double-click the number to reset it. This works in all inspector tabs.",
            ]),
            HelpSection("Speed and transitions", [
                "**Speed** plays the clip from a quarter of normal speed up to four times as fast; its sound follows.",
                "Choose **Ramp** to change the speed within the clip. Click the graph to add a speed point, drag it up or down (it snaps to common speeds), and double-click it to remove it; the speed changes smoothly between points. **Presets** has slow motion in the middle, a fast middle, speeding up and slowing down. The clip's length on the timeline follows.",
                "**Transition to next** blends the clip into the following one: **Cross Dissolve** or **Dip to Black**, with its duration. The two clips overlap for that time, so the video gets shorter.",
            ]),
            HelpSection("Stabilize", [
                "**Stabilize** smooths shaky handheld footage. VEdit measures how the camera moves in every frame (on your Mac, with the Vision framework), then moves and slightly enlarges the picture to cancel the shake. **Smoothing** sets how steady it gets: more smoothing needs more zoom, shown next to it. Measure again after trimming the clip much longer. It works for overlays too.",
            ]),
            HelpSection("Picture keyframes", [
                "**Picture Keyframes** animate the colour and framing within a clip. Move the playhead, set the colour and zoom, and click **Add Keyframe at Playhead**; between keyframes the picture changes smoothly. With keyframes, the colour sliders edit the keyframe at the playhead (or add one there). Keyframes are diamonds on the clip and stay with the pictures when you trim.",
            ]),
            HelpSection("Finish: denoise, sharpen, vignette", [
                "**Finish** reduces noise in dark or grainy footage, sharpens soft pictures, and darkens the corners with a vignette.",
            ]),
            HelpSection("Crop and orientation", [
                "Crop each edge, rotate in steps of 90°, and flip horizontally or vertically. **Framing** decides whether a clip of another shape is fitted into the frame with black bars (**Fit**) or fills it (**Fill**).",
            ]),
            HelpSection("Pan and zoom (Ken Burns)", [
                "**Pan & Zoom** moves slowly across the picture over the clip's length: from the **Start** framing (zoom and centre) to the **End** framing. The presets zoom in or out or pan in one direction. **Ease in and out** starts and stops the movement gently. It suits still pictures in particular.",
            ]),
            HelpSection("Colour", [
                "**Color Correction** sets exposure, contrast, saturation, temperature and tint. **Look** applies a preset (Black & White, Sepia, Vivid, …) or a .cube lookup table you load. **Fade** fades the picture in from and out to black.",
                "**Reset All Picture Settings** returns the clip to its original look.",
            ]),
            HelpSection("Colour grading", [
                "**Color Grading** has three colour wheels: **Lift** tints the shadows, **Gamma** the midtones and **Gain** the highlights. Drag the dot away from the centre to add that colour; the slider under each wheel makes that range darker or lighter. Double-click a wheel to reset it.",
                "The **Curve** editor bends the brightness of the picture (Master) or of one colour channel. Click to add a point, drag it, double-click it to remove it.",
            ]),
            HelpSection("Scopes", [
                "**View › Show Scopes** (⌥⌘S) shows a histogram, waveform or vectorscope of the picture in the preview, next to it. The histogram and waveform show where brightness clips at black or white; the vectorscope shows hue and saturation, with a line for skin tones.",
            ]),
            HelpSection("Blurring faces and regions", [
                "**Blur Faces & Regions** hides faces, number plates or screens. **Blur faces** finds faces in every frame and blurs them; **Add Region** blurs a fixed rectangle you place with its position and size. Choose blur or pixelate and the strength. It works on clips and on overlays.",
                "**Track from Playhead** makes a region follow what it covers (a face turning away, a car driving by): place the region over it at the playhead, then click the button. VEdit tracks it through the clip; **Stop Tracking** fixes it in place again.",
                "For an overlay, **Remove the background behind people** keeps only the people in the picture, like a green screen without the green.",
            ]),
        ]
        case .audio: [
            HelpSection("Clip sound", [
                "In the **Audio** tab, set the volume of the selected clip, mute it, and fade its sound in and out. The waveform in the timeline shows the result.",
            ]),
            HelpSection("Volume keyframes", [
                "**Volume Keyframes** change the volume within a clip or voice-over: add a keyframe at the playhead and set its level. The yellow line over the waveform shows the volume; drag its points up or down.",
            ]),
            HelpSection("J- and L-cuts", [
                "In a J-cut you hear the next clip before you see it; in an L-cut the sound of a clip goes on under the next one. Set it with **Split edit** in the Audio tab or **Split Edit to Next Clip** in the clip's context menu. A yellow J or L at the cut shows it; click it to change it. The clips need media beyond the cut, and a cut with a transition has no split edit.",
                "**Detach Audio** (in the Clip menu, the Audio tab or the context menu) moves a clip's sound into the voice-over row, where you can move and trim it on its own. The clip is muted.",
            ]),
            HelpSection("Cleanup and EQ", [
                "**Cleanup & EQ** improves recorded speech. **Enhance voice** sets everything at once; or set it yourself: **Low cut** removes rumble below 80 Hz, the three bands raise or lower the bass, the voice range and the treble, **Noise reduction** lowers steady background noise between words, and **Compression** evens out loud and quiet parts. It is available for clips, music and voice-overs and applies to playback and export.",
            ]),
            HelpSection("Loudness normalization", [
                "**Normalize loudness** makes all clips equally loud, measured in LUFS. Choose the target that fits where the video goes: -14 LUFS for streaming, -16 LUFS for online video, -23 LUFS for broadcast. VEdit measures each clip once in the background.",
            ]),
            HelpSection("Background music", [
                "**File › Add Music…** (⇧⌘M) puts an audio file under the whole video. Set its volume and fades, and let it loop until the video ends. It is normalized along with the clips.",
            ]),
            HelpSection("Voice-over", [
                "**Clip › Record Voice-over at Playhead** (⌥R) records from the microphone while the video plays from the playhead; choose the command again, or **Stop** in the Audio tab, to finish. The recording appears in its own row under the clips. Use headphones so the microphone doesn't pick up the video's sound.",
                "**Add Audio File at Playhead…** in the Audio tab places an existing recording instead. Drag a voice-over to move it, or its ends to trim it; set its volume and fades in the Audio tab. Recordings are kept in Movies › VEdit › Voice-overs.",
                "The first recording asks for permission to use the microphone. If you said no, allow VEdit in System Settings › Privacy & Security › Microphone.",
            ]),
            HelpSection("Ducking", [
                "While a voice-over speaks, the music is lowered by the **Amount** you set and comes back up afterwards; **Ramp** sets how gradually. **Also lower the clips' own sound** ducks the sound of the clips and overlays as well.",
            ]),
        ]
        case .titlesAndOverlays: [
            HelpSection("Titles", [
                "**Clip › Add Title at Playhead** (⌘T) adds text over the video. In the **Text** tab, type the text and choose its position, size, colour and an optional background box. Set when it starts, how long it stays, and its fade.",
                "In the timeline, drag a title to move it, or drag its ends to change when it starts and stops.",
            ]),
            HelpSection("Title styles and animation", [
                "**Template** sets up a lower third, a banner, a centred title, a caption or typewriter text in one click. **Style** draws the text plainly, as a lower third with an accent bar, or as a full-width banner; **Second line** adds a smaller line below. **Animation** fades the title, slides it up or in from the left, pops it in, or types it letter by letter.",
            ]),
            HelpSection("Shapes", [
                "**Clip › Add Shape at Playhead** adds a rectangle, rounded rectangle, ellipse or arrow, in the title row. Set its colour, size, outline or fill and rotation in the Text tab: point at something, or frame it.",
            ]),
            HelpSection("Following a subject", [
                "**Follow Subject…** (in the Text and Overlays tabs) makes a title or overlay move with something in the video. Drag a box around the subject in the preview; VEdit tracks it and the item keeps its distance to it. **Stop Following** keeps the item in one place again.",
            ]),
            HelpSection("Overlays and picture-in-picture", [
                "**Clip › Add Overlay at Playhead…** (⇧⌘O) shows a picture or a movie over the main video: a logo, a watermark or a second camera. PNG pictures keep their transparency.",
                "In the **Overlays** tab, place it with the corner buttons or exact position and size, set its opacity, add a white frame, and fade it in and out. A movie overlay can play its sound too.",
                "Several overlays stack; **Bring Forward** and **Send Backward** change which one is on top. Drag overlays in their timeline row like titles.",
            ]),
            HelpSection("Animating overlays", [
                "Under **Animation** in the Overlays tab, **Add Keyframe at Playhead** records the overlay's position, size and opacity at that moment. With two or more keyframes the overlay moves smoothly from one to the next. With keyframes, changing the placement edits the keyframe at the playhead, or adds one there. Keyframes are yellow diamonds in the timeline.",
            ]),
            HelpSection("Green screen", [
                "**Green screen** makes the green (or blue) background of a movie overlay transparent, so the person in front appears over the main video. **Tolerance** sets how much of the colour range is removed, **Softness** smooths the edges, and **Spill removal** takes the green tint off hair and edges.",
            ]),
        ]
        case .subtitles: [
            HelpSection("Subtitles", [
                "**Clip › Add Subtitle at Playhead** (⌥T) adds a line of text in the **Subtitles** tab and in its own row under the clips. Type the text, then set when it starts and how long it stays, or use **Start at Playhead** and **End at Playhead** while you play the video. Adding a subtitle while another is showing ends that one there.",
                "**More › Subtitles from Speech…** listens to the clips and voice-overs (not the music) and writes what is said as subtitles, split into lines of a readable length. The recognition runs on your Mac. For a language used for the first time, macOS has to download its speech model once; VEdit asks before it does.",
                "**More › Import SRT…** reads a SubRip subtitle file; **Export SRT…** writes one. Subtitles are drawn at the bottom of the picture when **Draw subtitles into the picture** is on. Otherwise the export can add them as a subtitle track that viewers switch on and off.",
            ]),
            HelpSection("Chapters", [
                "**Clip › Add Chapter Marker** (⌥M) marks the playhead's position as the start of a chapter. Rename chapters in the Subtitles tab and drag their green flags along the ruler. The exported movie lists the chapters in players such as QuickTime Player; the first one starts at the beginning.",
            ]),
        ]
        case .projects: [
            HelpSection(nil, [
                "**File › Save Project** (⌘S) stores the timeline with all settings as a .veditproj file. **Open…** (⌘O) and a double-click in Finder open it again. **New Project** (⌘N) starts over.",
                "A project refers to your media files; it doesn't copy them. VEdit remembers both where each file was and where it lies relative to the project, so a folder with the project and its media can be moved or copied to another Mac. Lookup tables are stored inside the project.",
                "VEdit asks before closing the window, quitting, or opening another project while there are unsaved changes.",
                "**File › Open Recent** lists the projects you opened or saved last.",
            ]),
            HelpSection("Autosave", [
                "While a project has unsaved changes, VEdit keeps a copy of them every 20 seconds. If VEdit stops unexpectedly, it offers to recover the changes the next time it starts. The copy is deleted when you save, discard the changes or quit normally.",
                "VEdit opens projects from older versions, but not those saved in a newer format: update VEdit to open them.",
            ]),
            HelpSection("Missing media", [
                "When a file can't be found, VEdit looks next to the project file. Clips that are still missing are left out and listed in a message.",
            ]),
        ]
        case .exporting: [
            HelpSection(nil, [
                "**File › Export…** (⌘E) writes the timeline to a movie file. Choose the size, frame rate, file type and encoding, then where to save it.",
            ]),
            HelpSection("Encoding", [
                "**Original quality** copies the video without re-encoding. It works only when all clips already match the output size and frame rate and no picture or sound setting is changed.",
                "**H.264** plays everywhere. **HEVC** makes smaller files of the same quality on newer devices. **ProRes 422** makes large files that suit further editing; it needs the QuickTime (.mov) file type.",
            ]),
            HelpSection("Subtitles and chapters", [
                "When the project has subtitles (not drawn into the picture) or chapters, the Export sheet offers to include them: a subtitle track viewers can switch on and off, and a chapter list for jumping through the movie. This works with every encoding, including original quality.",
            ]),
            HelpSection("Single frames and animated GIFs", [
                "**File › Export Current Frame…** (⇧⌘E) saves the picture at the playhead as PNG, JPEG, HEIC or TIFF, at the output size and with titles and overlays.",
                "**File › Export Animated GIF…** (⌥⌘E) turns the marked range (or the whole video) into an animated GIF. Choose its width, frame rate and whether it loops.",
            ]),
            HelpSection("While it runs", [
                "The sheet shows the progress; **Stop Export** cancels it and removes the partial file. When it is done, **Show in Finder** reveals the new movie. An existing file is replaced only once the export has succeeded, and files used in the project are never overwritten.",
            ]),
        ]
        case .shortcuts: [
            HelpSection(nil, [
                "Shortcuts without ⌘ (Space, arrows, I, O, J, K, L, M, N, ⌫ and the ⌥ keys) go to a text field instead while you type in one.",
            ]),
        ]
        case .troubleshooting: [
            HelpSection("A file can't be added", [
                "VEdit reads what AVFoundation reads. A movie in another format (AVI, MKV, WebM) needs converting first, for example to .mp4.",
            ]),
            HelpSection("Export fails", [
                "If **Original quality** isn't possible, choose H.264 or HEVC. ProRes needs the .mov file type. Check that the destination has enough free space.",
            ]),
            HelpSection("Subtitles from Speech isn't offered for my language", [
                "Speech recognition supports the languages macOS offers for it. If the speech model can't be downloaded, check the network connection once; afterwards recognition works offline.",
            ]),
            HelpSection("Caches", [
                "Still pictures are turned into short movies so they play like clips, and clips playing backwards use a reversed copy. Both are kept in ~/Library/Caches/VEdit and can be deleted at any time when VEdit isn't running.",
            ]),
            HelpSection("Version", [
                "**VEdit › About VEdit** shows the version and build. Source and issues: https://github.com/stbraun/vedit",
            ]),
        ]
        }
    }
}

struct HelpSection: Hashable {
    let heading: String?
    let paragraphs: [String]

    init(_ heading: String?, _ paragraphs: [String]) {
        self.heading = heading
        self.paragraphs = paragraphs
    }
}

enum HelpContent {
    struct ShortcutGroup: Hashable {
        let title: String
        let entries: [Shortcut]
    }

    struct Shortcut: Hashable {
        let keys: String
        let action: String
    }

    static let shortcuts: [ShortcutGroup] = [
        ShortcutGroup(title: "File", entries: [
            Shortcut(keys: "⌘N", action: "New project"),
            Shortcut(keys: "⌘O", action: "Open movies, pictures or a project"),
            Shortcut(keys: "⌘I", action: "Add clips to the end"),
            Shortcut(keys: "⇧⌘I", action: "Import media into the media bin"),
            Shortcut(keys: "⇧⌘M", action: "Add or replace background music"),
            Shortcut(keys: "⌘S", action: "Save project"),
            Shortcut(keys: "⇧⌘S", action: "Save project as"),
            Shortcut(keys: "⌘E", action: "Export"),
            Shortcut(keys: "⇧⌘E", action: "Export the current frame"),
            Shortcut(keys: "⌥⌘E", action: "Export an animated GIF"),
        ]),
        ShortcutGroup(title: "Edit", entries: [
            Shortcut(keys: "⌘Z", action: "Undo"),
            Shortcut(keys: "⇧⌘Z", action: "Redo"),
            Shortcut(keys: "⌥⌘A", action: "Select all clips"),
            Shortcut(keys: "⌥⌘C", action: "Copy the selected clip's settings"),
            Shortcut(keys: "⌥⌘V", action: "Paste clip settings to the selected clips"),
        ]),
        ShortcutGroup(title: "Clip", entries: [
            Shortcut(keys: "⌥I", action: "Trim start to playhead"),
            Shortcut(keys: "⌥O", action: "Trim end to playhead"),
            Shortcut(keys: "⌘B", action: "Split at playhead"),
            Shortcut(keys: "⌘D", action: "Duplicate the selected clip"),
            Shortcut(keys: "⌥F", action: "Freeze the frame at the playhead"),
            Shortcut(keys: "I", action: "Mark in"),
            Shortcut(keys: "O", action: "Mark out"),
            Shortcut(keys: "⌥X", action: "Clear marks"),
            Shortcut(keys: "M", action: "Add a marker at the playhead"),
            Shortcut(keys: "⌥←", action: "Go to the previous marker"),
            Shortcut(keys: "⌥→", action: "Go to the next marker"),
            Shortcut(keys: "⇧⌫", action: "Ripple delete the marked range"),
            Shortcut(keys: "⌥⌘←", action: "Move the selected clips left"),
            Shortcut(keys: "⌥⌘→", action: "Move the selected clips right"),
            Shortcut(keys: "⌘T", action: "Add a title at the playhead"),
            Shortcut(keys: "⇧⌘O", action: "Add an overlay at the playhead"),
            Shortcut(keys: "⌥T", action: "Add a subtitle at the playhead"),
            Shortcut(keys: "⌥M", action: "Add a chapter marker at the playhead"),
            Shortcut(keys: "⌥R", action: "Start or stop recording a voice-over"),
            Shortcut(keys: "⌫", action: "Remove the selected title, overlay, subtitle, voice-over or clip"),
        ]),
        ShortcutGroup(title: "Playback", entries: [
            Shortcut(keys: "Space", action: "Play or pause"),
            Shortcut(keys: "J", action: "Play backwards; again for faster"),
            Shortcut(keys: "K", action: "Stop"),
            Shortcut(keys: "L", action: "Play forwards; again for faster"),
            Shortcut(keys: "←", action: "Previous frame"),
            Shortcut(keys: "→", action: "Next frame"),
            Shortcut(keys: "⇧←", action: "Back 1 second"),
            Shortcut(keys: "⇧→", action: "Forward 1 second"),
            Shortcut(keys: "Home", action: "Go to start"),
            Shortcut(keys: "End", action: "Go to end"),
        ]),
        ShortcutGroup(title: "View", entries: [
            Shortcut(keys: "N", action: "Turn snapping on or off"),
            Shortcut(keys: "⌥⌘S", action: "Show or hide the scopes"),
            Shortcut(keys: "⌥⌘B", action: "Show or hide the media bin"),
        ]),
        ShortcutGroup(title: "Window", entries: [
            Shortcut(keys: "⌥⌘I", action: "Show or hide the inspector"),
            Shortcut(keys: "⌘?", action: "VEdit Help"),
        ]),
    ]
}
