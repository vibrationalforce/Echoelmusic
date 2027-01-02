import Foundation

/// The names of the places and controls the Learn chapters point to, as the app spells them
/// (Recovery 8, 2026-11-05). One list, so a chapter can only name a control that is on it: a path
/// is typed in these cases, and every name a chapter quotes in its text (between “ and ”) is the
/// title of one of them — `LearnGuideTests` holds both. Each title was looked up in
/// `EchoelStudio/App` when it was written here; where the model in this package already carries a
/// name (an engine, an instrument, an effect), the tests compare the title with it.
///
/// Nothing here is stored. A renamed control is renamed here too, or Learn sends the musician to a
/// button that is not there.
public enum StudioPlace: String, CaseIterable, Sendable {
    // The song menu and its sections.
    case songMenu, songSection, composeSection, exportSection, playAndSyncSection, connectSection, appSection
    case newSong, songSettings, browser, importMIDI, jam, learn
    // The bar of views at the bottom.
    case instrument, tracks, arrange, session, mixer, field, cycleTones, sky
    // The transport and its switches.
    case play, record, loop, keys, click, more, midiLearn, writeAutomation, fieldWindow
    // Tracks.
    case addTrack, audio, returnTrack, video, drums, editNotes
    // Recording and takes.
    case monitor, useTheWholeTake, unfoldTakes
    // The track editor, and its length menu at the bottom.
    case notes, steps, sound, done, quantize, chords
    case length, repeatTheClipTo, setTheLengthTo, restoreHiddenMIDI
    // Session.
    case addScene, stopAll, backToArrangement, launchQuantization
    // The Sound page.
    case synth, sampler, engine, wavetable, texture, wavetableFromFile, builtInShapes, songFiles
    case character, rule, density, evolveRate, seed, audioUnitInstrument, importAudioFile, useSample, cancel
    case sliceToPads, writeThePatternAsAClip, removeSlices, reverse
    // The step grid.
    case euclideanRhythm, rotateLater, rotateEarlier, accent
    // An audio region's menu in Arrange.
    case pitchAndTexture, pitchCorrection, granularTexture, fadesGainAndWarp, convertToMIDI
    // Effects and the mix.
    case details, effects, addEffect, echoel, audioUnits, masterEffects, mixAnalysis
    case measured, masking, suggestMaster, applyToMaster
    case eq, compressor, delay, reverb
    // Modulation and the body.
    case modulate, bodySource, off, heartRateStrap, camera, appleHealth, phoneMotion
    case heartRate, hrv, coherence, breath, tiltLeftRight, tiltForwardBack, turning, movement
    case invert, remove, tempo, fixed, flow
    // The Instrument page, its one row for the body while none of it is on, and the Song menu's
    // Flow switch.
    case bodyVoice, playOnTheKeys, mood, followPulse, bodyOff
    // The Field.
    case fullScreen, pattern, show, blendWith, externalDisplay, fieldOnExternalDisplay
    case cornerPin, resetCorners
    // The note grid over the Field: its switch, and Hold while the grid shows.
    case noteGrid, hold
    // Connections and the light show.
    case connections, artNet, sACN, admOSC, lightShow, lightShowMenu, fixturesAndCues, addFixture, addCue
    case go, blackout, look, snapshot, goThisCue, placeAtPlayhead, onTheTimeline, renderDMX, shareDMX
    // Export, and the submenu that holds the formats not in sight.
    case exportWAV, exportSpatialHeadphoneMix, exportStems, exportMIDI, exportEDL, exportOTIO
    case exportDAWproject, exportVideo, exportFieldLayer, headphoneSpatialMonitor, moreFormats
    // Siri and Shortcuts: the actions as the Shortcuts app lists them.
    case setTempo, launchScene, setKey, muteOrUnmuteTrack, stop, exportStemsAction
    // Help with the song's frame: its key, a style's parts, exact lengths.
    case score, scorePart, writtenFor, scoreClef, exportScore, showNotesAs
    case filmTiming, addHit, addFilmCue, lockToPicture
    case findKey, styles, useStyle, tempoCalculator, useForSong, idea, another, addToTrack
    // Genesis: generated parts with locks, new seeds, small steps and a blend between variations.
    case genesis, randomize, evolve, morph, listen, addTracks

    /// The name as it stands on the screen (or, for a button drawn as an icon, as VoiceOver says it).
    public var title: String {
        switch self {
        case .songMenu: "Song menu"
        case .songSection: "Song"
        case .composeSection: "Compose"
        case .exportSection: "Export"
        case .playAndSyncSection: "Play and Sync"
        case .connectSection: "Connect"
        case .appSection: "App"
        case .newSong: "New Song"
        case .jam: "Jam…"
        case .songSettings: "Song Settings…"
        case .browser: "Browser…"
        case .importMIDI: "Import MIDI…"
        case .learn: "Learn…"
        case .instrument: "Instrument"
        case .tracks: "Tracks"
        case .arrange: "Arrange"
        case .session: "Session"
        case .mixer: "Mixer"
        case .field: "Field"
        case .cycleTones: "Cycle Tones"
        case .sky: "Sky"
        case .play: "Play"
        case .record: "Record"
        case .loop: "Loop"
        case .keys: "Keys"
        case .click: "Click"
        case .more: "More"
        case .midiLearn: "MIDI Learn"
        case .writeAutomation: "Write Automation"
        case .fieldWindow: "Field Window"
        case .addTrack: "Add Track"
        case .audio: "Audio"
        case .returnTrack: "Return"
        case .video: "Video"
        case .drums: "Drums"
        case .editNotes: "Edit Notes"
        case .monitor: "Monitor"
        case .details: "Details"
        case .useTheWholeTake: "Use the Whole Take"
        case .unfoldTakes: "Unfold Takes"
        case .notes: "Notes"
        case .steps: "Steps"
        case .sound: "Sound"
        case .done: "Done"
        // The note editor's menu of Quantize and Humanize, named as its first section is; it was
        // "Timing" until the simplify audit of 2026-11-27 (SIMP-10b: one word per function).
        case .quantize: "Quantize"
        case .chords: "Chords"
        case .length: "Length"
        case .repeatTheClipTo: "Repeat the Clip to"
        case .setTheLengthTo: "Set the Length to"
        case .restoreHiddenMIDI: "Restore Hidden MIDI"
        case .addScene: "Add Scene"
        case .stopAll: "Stop All"
        case .backToArrangement: "Back to Arrangement"
        // The menu at the foot of Session: "Launch" and how long a launch waits.
        case .launchQuantization: "Launch"
        case .synth: "Synth"
        case .sampler: "Sampler"
        case .engine: "Engine"
        case .wavetable: "Wavetable"
        case .texture: "Texture"
        case .wavetableFromFile: "Wavetable from File…"
        case .builtInShapes: "Built-in Shapes"
        case .songFiles: "Song Files"
        case .character: "Character"
        case .rule: "Rule"
        case .density: "Density"
        case .evolveRate: "Evolve Rate"
        case .seed: "Seed"
        case .audioUnitInstrument: "Audio Unit Instrument"
        case .importAudioFile: "Import Audio File…"
        case .useSample: "Use Sample"
        case .cancel: "Cancel"
        case .sliceToPads: "Slice to Pads"
        case .writeThePatternAsAClip: "Write the pattern as a clip"
        case .removeSlices: "Remove Slices"
        case .reverse: "Reverse"
        case .euclideanRhythm: "Euclidean Rhythm"
        case .rotateLater: "Rotate Later"
        case .rotateEarlier: "Rotate Earlier"
        case .accent: "Accent"
        case .pitchAndTexture: "Pitch & Texture…"
        case .pitchCorrection: "Pitch Correction"
        case .granularTexture: "Granular Texture"
        case .fadesGainAndWarp: "Fades, Gain & Warp…"
        case .convertToMIDI: "Convert to MIDI…"
        case .effects: "Effects"
        case .addEffect: "Add Effect"
        case .echoel: "Echoelmusic"
        case .audioUnits: "Audio Units"
        case .masterEffects: "Master Effects"
        case .mixAnalysis: "Mix Analysis…"
        case .measured: "Measured"
        case .masking: "Masking"
        case .suggestMaster: "Suggest Master"
        case .applyToMaster: "Apply to Master"
        case .eq: "EQ"
        case .compressor: "Compressor"
        case .delay: "Delay"
        case .reverb: "Reverb"
        case .modulate: "Modulate"
        case .bodySource: "Body Source"
        case .off: "Off"
        case .heartRateStrap: "Heart Rate Strap"
        case .camera: "Camera (fingertip on the rear lens)"
        case .appleHealth: "Apple Health (Apple Watch)"
        case .phoneMotion: "Phone Motion"
        case .heartRate: "Heart Rate"
        case .hrv: "HRV"
        case .coherence: "Coherence"
        case .breath: "Breath"
        case .tiltLeftRight: "Tilt Left/Right"
        case .tiltForwardBack: "Tilt Forward/Back"
        case .turning: "Turning"
        case .movement: "Movement"
        case .invert: "Invert"
        case .remove: "Remove"
        case .tempo: "Tempo"
        case .fixed: "Fixed"
        case .flow: "Flow"
        case .bodyVoice: "Body Voice"
        case .playOnTheKeys: "Play on the Keys"
        case .mood: "Mood"
        case .followPulse: "Follow Pulse (Flow)"
        // The Instrument page's row for the body while no source is on, the Body Voice is off and
        // the tempo is Fixed (SIMP-6, `InstrumentPage`); the row shows this title.
        case .bodyOff: "Body: Off"
        case .fullScreen: "Full Screen"
        case .pattern: "Pattern"
        case .show: "Show"
        case .blendWith: "Blend With"
        case .externalDisplay: "External Display"
        case .fieldOnExternalDisplay: "Field on External Display"
        case .cornerPin: "Corner Pin"
        case .resetCorners: "Reset Corners"
        // The grid's switch is drawn as an icon in the bar under the Instrument page's Field and in
        // the full screen's bar; the app labels it, and Hold, with these titles (G5).
        case .noteGrid: "Note Grid"
        case .hold: "Hold"
        case .connections: "Connections…"
        case .artNet: "Art-Net"
        case .sACN: "sACN (E1.31)"
        case .admOSC: "ADM-OSC"
        case .lightShow: "Light Show"
        case .lightShowMenu: "\(Self.lightShow.title)…"
        case .fixturesAndCues: "Fixtures and Cues…"
        case .addFixture: "Add Fixture"
        case .addCue: "Add Cue"
        case .go: "GO"
        case .blackout: "Blackout"
        case .look: "Look"
        case .snapshot: "Snapshot"
        case .goThisCue: "GO This Cue"
        case .placeAtPlayhead: "Place at Playhead"
        case .onTheTimeline: "On the Timeline"
        case .renderDMX: "Render DMX"
        case .shareDMX: "Share DMX (CSV)"
        case .exportWAV: "Export WAV…"
        case .exportSpatialHeadphoneMix: "Export Spatial Headphone Mix (WAV)…"
        case .exportStems: "Export Stems…"
        case .exportMIDI: "Export MIDI…"
        case .exportEDL: "Export EDL for Resolve"
        case .exportOTIO: "Export for Resolve (OTIO)"
        case .exportDAWproject: "Export DAWproject"
        case .exportVideo: "Export Video…"
        case .exportFieldLayer: "Export Field Layer (Alpha)"
        case .headphoneSpatialMonitor: "Headphone Spatial Monitor"
        case .moreFormats: "More Formats"
        case .setTempo: "Set Tempo"
        case .launchScene: "Launch Scene"
        case .setKey: "Set Key"
        case .muteOrUnmuteTrack: "Mute or Unmute Track"
        case .stop: "Stop"
        case .exportStemsAction: "Export Stems"
        case .findKey: "Find Key…"
        case .styles: "Styles…"
        case .useStyle: "Use Style"
        case .score: "Score…"
        case .scorePart: "Part"
        case .writtenFor: "Written for"
        case .scoreClef: "Clef"
        case .exportScore: "Export Score"
        case .showNotesAs: "Show Notes As"
        case .filmTiming: "Film Timing…"
        case .addHit: "Add Hit at Playhead"
        case .addFilmCue: "Add Cue at Playhead"
        case .lockToPicture: "Lock to Picture"
        case .tempoCalculator: "Tempo Calculator…"
        case .useForSong: "Use for Song"
        case .idea: "Idea…"
        case .another: "Another"
        case .addToTrack: "Add to Track"
        case .genesis: "Genesis…"
        case .randomize: "Randomize"
        case .evolve: "Evolve"
        case .morph: "Morph"
        case .listen: "Listen"
        case .addTracks: "Add Tracks"
        }
    }

    /// The place whose title is `title`; nil for a name the list does not hold.
    public init?(title: String) {
        guard let place = Self.allCases.first(where: { $0.title == title }) else { return nil }
        self = place
    }
}

/// One chapter of Learn: what a part of the app does today and the way to it.
public struct LearnChapter: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    /// One line, shown in the list under the title.
    public let summary: String
    /// The text, a paragraph each. A control's name stands between “ and ”.
    public let paragraphs: [String]
    /// The ways to the chapter's controls, each from where the musician starts.
    public let paths: [[StudioPlace]]
    /// Words a search should find the chapter by that its text does not use.
    public let keywords: [String]

    public init(id: String, title: String, summary: String, paragraphs: [String],
                paths: [[StudioPlace]], keywords: [String] = []) {
        self.id = id
        self.title = title
        self.summary = summary
        self.paragraphs = paragraphs
        self.paths = paths
        self.keywords = keywords
    }

    /// Every name the text quotes, in the order it quotes them.
    public var quotedNames: [String] {
        (paragraphs + [summary]).flatMap(LearnGuide.quotedNames(in:))
    }

    /// A path as one line, the steps joined by an arrow.
    public static func line(_ path: [StudioPlace]) -> String {
        path.map(\.title).joined(separator: " › ")
    }

    /// A path as VoiceOver says it.
    public static func spoken(_ path: [StudioPlace]) -> String {
        path.map(\.title).joined(separator: ", then ")
    }
}

/// The chapters of Learn and the search over them. Data, not views: the page draws what is here.
public enum LearnGuide {
    /// The chapters, in reading order.
    public static let chapters: [LearnChapter] = [
        LearnChapter(
            id: "firstTrack", title: "Your First Track and Recording",
            summary: "Add a track, play it on the keys, and record.",
            paragraphs: [
                "Tap the song name at the top and choose “New Song”. \(StarterProject.empty.title) starts with one instrument track. \(StarterProject.fourTracks.title) sets up keys, bass, lead and drums for you to play.",
                "Open “Tracks” in the bar of views at the bottom and use “Add Track”: “Instrument”, “Drums”, “Audio”, “Video” or “Return”. Tap an instrument track to open its editor. The length menu at the bottom of the editor repeats a clip or sets its length, from one bar to sixteen.",
                "The “Keys” under the views play the live track. “Record” in the transport starts the song and records the armed track; with nothing armed, it records the track the keys play. A MIDI take becomes a new clip, as one undo step.",
                "To record audio, arm an audio track with the round record button on its row and choose its input in the track’s “Details” on the “Mixer”: the input menu also holds “Monitor”. Takes stay on the device.",
                "Every edit is one undo step: Undo and Redo sit beside the “Song menu”. Songs save on their own.",
            ],
            paths: [[.songMenu, .songSection, .newSong], [.tracks, .addTrack], [.record], [.mixer, .details, .monitor]],
            keywords: ["start", "begin", "microphone", "input", "arm", "undo", "save"]),
        LearnChapter(
            id: "jam", title: "Play Together in a Nearby Jam",
            summary: "Play your own song in time with another musician on iPhone or iPad.",
            paragraphs: [
                "Open “Jam…” under “Connect” in the “Song menu”. One player hosts. On each other device, choose to join, tap the host’s name and wait for the host to let you in.",
                "The host sets the tempo and time signature and controls when playback starts and stops. Each device plays its own song and audio. You can close the Jam page to play your instrument and return to it to leave.",
            ],
            paths: [[.songMenu, .connectSection, .jam]],
            keywords: ["collaboration", "sync", "host", "join"]),
        LearnChapter(
            id: "sixteenBars", title: "From One Bar to Sixteen",
            summary: "Repeat a short clip into a longer part, or set its length.",
            paragraphs: [
                "Open a clip in the editor: tap an instrument track in “Tracks”, or touch and hold a clip in “Arrange” for “Edit Notes”. The “Length” menu at the bottom of the editor shows how many bars the clip lasts.",
                "“Repeat the Clip to” repeats what the clip holds until it is 2, 4, 8 or 16 bars long, so a one-bar beat becomes sixteen bars of that beat; a note that rang past the old end is cut there in every copy, so the repeat sounds as the clip did. “Set the Length to” changes what plays without removing MIDI. A shorter end hides the rest; lengthen the clip or choose “Restore Hidden MIDI” to hear it again, even after reopening the song. Each change is one undo step.",
                "A length that would run into the next clip on the track is dimmed, and the menu says why. Before repeating notes played in by hand, “Quantize” beside “Chords” on the “Notes” page puts them on the grid.",
            ],
            paths: [[.tracks, .length, .repeatTheClipTo], [.arrange, .editNotes, .length]],
            keywords: ["extend", "loop", "copy", "phrase", "humanize", "timing"]),
        LearnChapter(
            id: "comping", title: "Comping and Loop Record",
            summary: "Record pass after pass, then choose the best stretch of each.",
            paragraphs: [
                "With “Loop” on, the song repeats from bar 1 to the end of its last bar. When that loop is two bars or longer, a take keeps recording through every repeat and each pass becomes a take of its own; the line under the transport counts them. On a one-bar loop an audio take runs on as one recording, and so does a first take on a song that plays nothing yet; a MIDI take over a one-bar beat is played into that bar, pass over pass. Loop record is in beta.",
                "The takes of a track stack as lanes under its row in “Arrange”, oldest on top. Tap a bar on a lane to use that take there, or swipe along a lane to use it for the stretch swiped. Touch and hold a lane for “Use the Whole Take” or “Unfold Takes”.",
                "Comping never changes a take: it only chooses which one sounds where, and every choice is one undo step.",
            ],
            paths: [[.loop], [.arrange]],
            keywords: ["takes", "comp", "lanes", "overdub", "passes", "beta"]),
        LearnChapter(
            id: "sound", title: "The Sound Page and the Engines",
            summary: "Choose an instrument and an engine, and shape its sound.",
            paragraphs: [
                "Tap an instrument track, then “Sound” at the top of the editor. “Instrument” chooses “Synth”, “Drums” or “Sampler”; “Audio Unit Instrument” plays an installed instrument from another maker.",
                "On the synth, “Engine” picks how the voice is made. “Wavetable” plays a table of single cycles: “Built-in Shapes”, or “Wavetable from File…” cuts the cycles from an audio file of your own, and “Song Files” reuses one the song already holds. “Character” moves through the table.",
                "Choose Echoel Acid in Bass. Turn “Character” for more drive. Overlap notes for a slide, or repeat a held pitch to keep the envelopes running. Velocity 100 and above adds a filter sweep. Leave a gap for a fresh attack.",
                "“Texture” builds a tone from a row of cells that changes as it plays: “Rule” sets how the row evolves, “Density” how many partials sound, “Evolve Rate” how fast it changes and “Seed” the row each note starts from.",
                "In Sampler, choose “Import Audio File…” and pick a sound. Tap Play to listen, “Use Sample” to play it across the keyboard, or “Cancel” to keep your current sound.",
            ],
            paths: [[.tracks, .sound, .engine], [.tracks, .sound, .wavetableFromFile]],
            keywords: ["synth", "preset", "patch", "wavetable", "texture", "oscillator", "plugin"]),
        LearnChapter(
            id: "drums", title: "Drums and Slice to Pads",
            summary: "Program a beat on the step grid, or cut a break into pads.",
            paragraphs: [
                "“Add Track” › “Drums” adds a drum track with an empty one-bar clip. Tap the track: “Steps” shows one row per kit piece. Tap a step to set or clear a hit, hold it for an “Accent”.",
                "Touch and hold a row's name for “Euclidean Rhythm”, which spreads a number of hits evenly over the clip, and “Rotate Later” or “Rotate Earlier”.",
                "To play a drum loop as pads, put the file on a “Sampler” track and use “Slice to Pads” on its “Sound” page. It cuts the file at its hits into up to 16 pads from note 36; with “Write the pattern as a clip” on, it also writes the loop as a clip so the break plays at the song's tempo. Each pad has its start, its tune and “Reverse”; “Remove Slices” takes them away.",
            ],
            paths: [[.tracks, .addTrack, .drums], [.tracks, .sound, .sliceToPads]],
            keywords: ["beat", "steps", "kit", "break", "slicer", "pads", "euclid"]),
        LearnChapter(
            id: "session", title: "Clips and Scenes in Session",
            summary: "Launch clips and scenes on the next bar, then give the tracks back to the arrangement.",
            paragraphs: [
                "To stay on the timeline, hold “Arrange” and choose Arrange Only. Add a track and tap an empty bar on a new instrument track. Hold a track name to link another clip, or hold a block and choose Loop These Bars. Show All Views restores the view bar.",
                "Each running clip shows its own bar and beat. VoiceOver offers Read Loop Position. Hold a queued clip to cancel just that launch. Changing views keeps the same tracks playing.",
                "“Session” in the bar of views shows the song's instrument and audio tracks as columns and its scenes as rows. Tap a clip to launch it: it starts on the next bar and plays as a loop, and while it waits it counts down what is left. The button at the start of a row launches its scene: every track with a clip in that row plays it, and the clips of the other tracks stop. A launch starts the song if it is stopped.",
                "Tap an empty slot to make a clip there: on an instrument track a one-bar clip that opens in the editor, on an audio track a loop from a file. “Add Scene” adds a row. Touch and hold a clip of notes for “Edit Notes”; on an audio clip the same hold sets how many bars it loops.",
                "A track that plays a clip from here leaves the arrangement: its parts in “Arrange” stay silent until “Back to Arrangement” lets the arrangement play every such track again, at once. “Stop All” stops every clip, one still waiting too, and the stop button beside a track's name stops that track's clip. “Launch” at the foot of the view sets how long a launch waits: a bar, a quarter note or not at all.",
            ],
            paths: [[.session, .addScene], [.session, .backToArrangement], [.session, .launchQuantization]],
            keywords: ["live", "perform", "gig", "trigger", "matrix", "quantization"]),
        LearnChapter(
            id: "effects", title: "Pan, Effects and Mix Analysis",
            summary: "Try stereo pan without changing your song, add effects and measure the mix.",
            paragraphs: [
                "On the “Mixer”, drag a track’s pan sideways. Tap to enter a value or double-tap to center it. With a mono source and the master centered, each channel gets half the signal power at the center. For stereo tracks, pan scales each side separately. Moving right fades the left channel without sending its sound to the right.",
                "On the “Mixer”, “Details” on a strip holds what the channel needs beside its fader: sends, routing, body mapping and “Effects”, which opens that track's insert chain. The master's “Details” open “Master Effects”. “Add Effect” offers the “Echoelmusic” effects — “EQ”, “Compressor”, “Delay”, “Reverb” and more — and installed “Audio Units”.",
                "On an audio region in “Arrange”, touch and hold for “Pitch & Texture…”: “Pitch Correction” and “Granular Texture” are rendered into the region offline.",
                "“Mix Analysis…” in the master's effects measures the song offline: loudness, true peak and stereo image under “Measured”, tracks that share their strongest octave under “Masking”, and a master chain under “Suggest Master”, with every number it comes from. Nothing changes until “Apply to Master”, which replaces the master's effects as one undo step.",
            ],
            paths: [[.mixer], [.mixer, .details, .effects, .addEffect], [.mixer, .details, .masterEffects, .mixAnalysis]],
            keywords: ["fx", "insert", "master", "loudness", "lufs", "pitch correction", "Stereopanorama", "balance"]),
        LearnChapter(
            id: "body", title: "Modulation and Body Sources",
            summary: "Let a pulse, a breath or the phone's movement move a sound.",
            paragraphs: [
                "Choose a source under “Song menu” › “Connect” › “Body Source”: “Heart Rate Strap” or “Camera (fingertip on the rear lens)”, one at a time, and “Phone Motion” beside any of them. “Off” stops them all.",
                "In “Arrange”, touch and hold a track's name for “Modulate” and choose what moves what, for example “Heart Rate”, “HRV”, “Coherence”, “Breath”, “Tilt Left/Right”, “Tilt Forward/Back”, “Turning” or “Movement” onto a volume, a pan or a synth value. Each route has its depth, “Invert” and “Remove”.",
                "Know the limits. HRV needs about 8 clean beats and coherence about 16 before they add anything; a camera reading takes a still fingertip. The body never sets the beat. On the “Instrument” view, “Tempo” offers “Flow”, which waits for a steady pulse and then moves the tempo one step per bar, and “Fixed”, which keeps it where you set it. While no body source is on, “Body Voice” is off and the tempo is “Fixed”, the view shows the body as one row, “Body: Off”, with “Tempo” inside it.",
                "Body readings are for self-observation only, not a diagnosis. They stay on the device unless you share them yourself in “Connections…”.",
            ],
            paths: [[.songMenu, .connectSection, .bodySource], [.arrange, .modulate], [.instrument, .tempo],
                    [.instrument, .bodyOff, .tempo]],
            keywords: ["pulse", "heart", "bpm", "strap", "watch", "motion", "lfo", "route"]),
        LearnChapter(
            id: "instrumentBody", title: "The Instrument and the Body",
            summary: "Body Voice, Mood and Flow: the Instrument page and what the body changes there.",
            paragraphs: [
                "“Instrument” in the bar of views is the page for playing with the body. “Body Voice” adds a pad that the keys play: your breath swells its level, coherence opens and brightens its sound, and your pulse sets its vibrato. It is silent until switched on. If the keys play another track, “Play on the Keys” gives them back to it, and “Modulate” under it shows and changes how the body moves it. While no body source is on, “Body Voice” is off and the tempo is “Fixed”, the page shows the body as one row, “Body: Off”, that opens to “Body Source”, “Body Voice” and “Tempo”.",
                "Breath is read from the timing of your heartbeats, so it joins after a few slow, even breaths. Choose a source first under “Song menu” › “Connect” › “Body Source”.",
                "“Mood” sets a few of the synth's own values at once — its cutoff, resonance, character and filter — under one name: Warm, Clear, Dark or Bright. It changes the synth track the keys play, one undo step, and every value stays on its “Sound” page to change further.",
                "“Tempo” chooses “Fixed”, the song's own tempo, or “Flow”, which waits for a steady pulse and then moves the tempo one bounded step per bar, gliding there. The same switch is “Follow Pulse (Flow)” under “Song menu” › “Play and Sync”. While it flows, a tap on the tempo in the transport holds it where it is. While a MIDI clock or a jam sets the pace, Flow cannot be chosen.",
                "Readings are for self-observation only, not a diagnosis. Do not play the Instrument while driving or steering a boat, or under the influence of alcohol or drugs.",
            ],
            paths: [[.instrument, .bodyVoice], [.instrument, .bodyOff, .bodyVoice], [.instrument, .mood],
                    [.songMenu, .playAndSyncSection, .followPulse]],
            keywords: ["pad", "breath", "vibrato", "preset", "tempo", "pulse", "follow", "bpm", "hold"]),
        LearnChapter(
            id: "field", title: "The Field and an External Screen",
            summary: "A picture that moves with the song, on the phone or a projector.",
            paragraphs: [
                "“Field” in the bar of views shows the picture; “Field Window” in the transport keeps it as a small window over the other views, and “Full Screen” fills the screen with it.",
                "“Note Grid”, under the picture on the “Instrument” page and in “Full Screen”, lays notes over the picture for the track the keys play — the song's scale across, an octave a row with the lowest at the bottom — and “Hold” keeps each note sounding until its cell is touched again; a drum kit and a sliced sampler keep their pads.",
                "The button with the palette, “Pattern”, chooses the look, a second look under “Blend With”, and under “Show” a meter of the master in its place.",
                "Connect a display or projector and the Field goes out there; “Field on External Display” under “External Display” turns that off. “Corner Pin” squares a projected picture, and “Reset Corners” takes it back.",
            ],
            paths: [[.field, .pattern], [.field, .pattern, .externalDisplay], [.instrument, .noteGrid],
                    [.field, .fullScreen, .noteGrid]],
            keywords: ["visual", "picture", "projector", "screen", "monitor", "beamer", "playable"]),
        LearnChapter(
            id: "light", title: "Light Cues",
            summary: "Patch fixtures, build cues and run a light show with the song.",
            paragraphs: [
                "Open “Light Show…” under “Connect” in the “Song menu”. From “Connections…” you can also choose “Fixtures and Cues…”. “Add Fixture” patches a fixture from its profile; “Add Cue” makes a new cue with the values of the cue showing now.",
                "“GO” starts the next cue with a fade, “GO This Cue” a chosen one, and “Blackout” fades every light to dark. A cue's “Look” is a “Snapshot” or follows the song's key, level and beat.",
                "“Place at Playhead” puts a cue on the song; the placed ones are listed “On the Timeline” and start where they stand. The light goes out through the “Art-Net” and “sACN (E1.31)” connections, which are off until you switch one on. “Render DMX” writes the show as a file to share with “Share DMX (CSV)”.",
            ],
            paths: [[.songMenu, .connectSection, .lightShowMenu], [.songMenu, .connectSection, .connections, .fixturesAndCues]],
            keywords: ["dmx", "lighting", "fixture", "cue", "artnet", "show"]),
        LearnChapter(
            id: "score", title: "Score, Parts and MusicXML",
            summary: "The song's notes as written music, to read, edit, print and hand over.",
            paragraphs: [
                "“Score…” in the “Song menu” under “Compose” writes the arrangement's instrument tracks as music: bars, voices, ties, triplets, beams and drum notation. Loosely played notes are read on the shortest note you pick; the notes in the song stay exactly as you played them. While the song plays, a line shows where it is.",
                "“Part” shows one track alone. “Written for” sets its transposition, so a B♭ clarinet reads D4 where C4 sounds, and “Clef” its staves. Neither changes the sound, and one Undo takes each back.",
                "In a clip, “Show Notes As” at the bottom changes between the piano roll, steps and the score. All show the same notes and the same selection: tap a note in the score, then move it with the arrows or delete it.",
                "“Export Score” writes the full score, or the part you see, as a PDF for paper or as MusicXML for notation programs. What a MusicXML file cannot hold, such as pitch bends, is named after the export.",
            ],
            paths: [[.songMenu, .composeSection, .score]],
            keywords: ["score", "sheet", "notation", "notes", "part", "transpose", "clef", "musicxml", "pdf", "print",
                       "clarinet", "saxophone", "staff", "sheet music"]),
        LearnChapter(
            id: "notesFromAudio", title: "Notes from a Recording",
            summary: "A sung, whistled or played melody becomes notes you can edit. The recording stays.",
            paragraphs: [
                "Touch and hold an audio region in “Arrange” and choose “Convert to MIDI…”. It hears one voice at a time, not chords and not drums, and nothing changes in the song yet: every note it finds stands in a list with its time and its pitch.",
                "Listen to the notes alone, leave out the ones you do not want and move a wrong one by semitones. A note marked Uncertain may never have been played: two tones at once can read as a third.",
                "The notes can keep vibrato and slides, heard on the built-in synth, or land on a grid and in the song's key. Added to the song, they are one Undo; the recording still plays beside them.",
            ],
            paths: [[.arrange]],
            keywords: ["transcribe", "transcription", "audio", "midi", "melody", "sing", "vibrato", "slide", "notes"]),
        LearnChapter(
            id: "film", title: "Film Timing, Cues and Hits",
            summary: "Write to picture: timecode, points that keep their frame, and a tempo that meets them.",
            paragraphs: [
                "“Film Timing…” in the “Song menu” under “Compose” sets how your picture counts frames, from 23.976 to 60 a second, with drop-frame at 29.97 and 59.94, and the timecode at the song's start. The position in the transport then shows the timecode too.",
                "“Add Hit at Playhead” and “Add Cue at Playhead” put a point on the frame under the playhead. A point keeps its frame when the tempo changes, while a marker keeps its bar. A marker's menu turns it into a point with “Lock to Picture”.",
                "Hold a point over the ruler to move it by one frame, or to land the nearest bar line on it. Landing sets the tempo before the point; video and subtitles stay where they are on the clock, notes and audio follow the tempo, and one Undo takes it all back.",
                "Points go out with the markers in every timeline handed to a picture editor. At the film's own frame rate it starts at the film's timecode.",
            ],
            paths: [[.songMenu, .composeSection, .filmTiming]],
            keywords: ["film", "timecode", "smpte", "hit", "cue", "frame", "drop frame", "picture", "score", "tempo"]),
        LearnChapter(
            id: "keyAndStyle", title: "Key, Styles and the Tempo Calculator",
            summary: "Help with a song's frame: its key, what a style is made of, exact lengths.",
            paragraphs: [
                "“Find Key…” in the “Song menu” under “Compose” reads the notes on the tracks played on keys and names the major or minor key they fit best, with the runner-up. It is a proposal: nothing is set until “Use for Song”, and one Undo takes that back. Drum kits and sliced samplers are left out, because their notes pick a sound, not a pitch.",
                "“Styles…”, there too, lists styles by family. A style's page shows what it is usually made of: a tempo, a time signature, a scale, a tone system and a swing. Tick the parts you want, and “Use Style” sets them in one step; the key's root stays yours and no note is written. The lines on sound and mix under it are reference notes, not rules.",
                "“Tempo Calculator…” shows bar and note lengths at the song's tempo, or at one you type or tap, in seconds, milliseconds and hertz, with samples and video frames. No value is rounded: a long one is shortened with three dots, and a long press shows it whole, as on every value field of the app.",
                "“Idea…”, there too, proposes chords for the song's key, one a bar, with a bass line if you want one. “Another” gives the next idea. Nothing is written until “Add to Track”, which puts the idea on the track as a new clip after its last one, and one Undo takes it back. The key, the tempo and the sound stay yours.",
                "“Genesis…”, there too, writes chords, bass, melody, arpeggio and texture for the song's key from seeds, on the device; no model runs. Up to eight variations are offered at once. “Randomize” gives every part that is not locked a new seed, “Evolve” changes one bar of each part that is not locked, and “Morph” takes bars from the variation you pick, more of them the further you set it. A locked part keeps its notes. “Listen” plays the result on its own; nothing is written until “Add Tracks”, which adds one track per part after the song, and one Undo takes them all back.",
            ],
            paths: [[.songMenu, .composeSection, .findKey], [.songMenu, .composeSection, .styles],
                    [.songMenu, .composeSection, .tempoCalculator], [.songMenu, .composeSection, .idea],
                    [.songMenu, .composeSection, .genesis]],
            keywords: ["key", "scale", "style", "genre", "tempo", "calculator", "delay", "hertz", "swing", "exact",
                       "idea", "chords", "compose", "progression", "genesis", "bass", "melody", "arpeggio", "texture",
                       "generate", "variation", "seed", "lock", "evolve", "morph"]),
        LearnChapter(
            id: "export", title: "Export to Resolve, DAWproject, MIDI, Stems and Spatial",
            summary: "Take the song to another app, an editor or a DAW.",
            paragraphs: [
                "Every export is in the “Song menu” under “Export”; a finished file comes up in the share sheet. WAV, stems, MIDI and video are right there; every other format is under “More Formats”.",
                "“Export WAV…” renders the arrangement and reports its loudness and true peak. “Export Stems…” writes one WAV per track the mix hears, before the master effects. “Export MIDI…” writes a Standard MIDI File, and “Export Video…” the song as an MP4.",
                "For DaVinci Resolve, “More Formats” holds “Export EDL for Resolve” and “Export for Resolve (OTIO)”, which write the song's video and audio parts with their files, and “Export Field Layer (Alpha)”, which writes the Field alone with transparency. “Export DAWproject”, there too, hands tracks, clips, notes, tempo, markers and audio to another DAW.",
                "Spatial: “Headphone Spatial Monitor” under “Play and Sync” places every track around you on headphones, and “Export Spatial Headphone Mix (WAV)…” under “More Formats” renders exactly that. “ADM-OSC” in “Connections…” sends every track as an audio object to an immersive renderer.",
            ],
            paths: [[.songMenu, .exportSection], [.songMenu, .exportSection, .moreFormats],
                    [.songMenu, .playAndSyncSection, .headphoneSpatialMonitor]],
            keywords: ["resolve", "edl", "otio", "dawproject", "midi", "stems", "wav", "video", "spatial", "share"]),
        LearnChapter(
            id: "siri", title: "Siri and Shortcuts",
            summary: "Play, stop and change the open song by voice or with a shortcut.",
            paragraphs: [
                "Echoelmusic's actions are in the Shortcuts app and work with Siri, Spotlight and the Action button: “Play”, “Stop”, “Set Tempo”, “Add Track”, “Launch Scene”, “Set Key”, “Mute or Unmute Track” and “Export Stems”.",
                "Say, for example, \"Play Echoelmusic\", \"Set the tempo in Echoelmusic\" or \"Export stems in Echoelmusic\". Each change to the song is one undo step, and finished stems come up in the share sheet.",
            ],
            paths: [[.songMenu, .exportSection, .exportStems]],
            keywords: ["siri", "shortcuts", "voice", "spotlight", "action button"]),
        LearnChapter(
            id: "safety", title: "Safety",
            summary: "Light, level and what body readings are for.",
            paragraphs: [
                "Light and the Field never change faster than three times a second (3 Hz). Listen at a moderate level, especially on headphones; a new song starts with the master 6 dB down, and you raise it on the “Mixer”. Body readings are for self-observation only, never a diagnosis.",
            ],
            paths: [[.mixer]],
            keywords: ["flash", "volume", "hearing", "health", "privacy"]),
    ]

    /// The chapters a search for `query` finds, in reading order: every word of the query must
    /// appear in the chapter's title, summary, text, paths or keywords, without regard to case
    /// or accents. An empty query finds every chapter.
    public static func search(_ query: String, in chapters: [LearnChapter] = LearnGuide.chapters) -> [LearnChapter] {
        let words = query.split(whereSeparator: { $0.isWhitespace }).map { fold(String($0)) }
        guard !words.isEmpty else { return chapters }
        return chapters.filter { chapter in
            let haystack = fold(([chapter.title, chapter.summary] + chapter.paragraphs + chapter.keywords
                                 + chapter.paths.flatMap { $0.map(\.title) }).joined(separator: " "))
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    /// Every name `text` quotes between “ and ”.
    public static func quotedNames(in text: String) -> [String] {
        var names: [String] = []
        var rest = text[...]
        while let open = rest.firstIndex(of: "“") {
            let after = rest.index(after: open)
            guard let close = rest[after...].firstIndex(of: "”") else { break }
            names.append(String(rest[after..<close]))
            rest = rest[rest.index(after: close)...]
        }
        return names
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
