/// A readable description of every command: a stable name, a title for the Undo menu, a
/// sentence for people and for the agent, and the parameters. The agent's tool list and the
/// MIDI-learn picker are built from this, so a command without an entry cannot exist —
/// `spec(for:)` switches over every `Kind`, and the compiler enforces that the switch is complete.
public struct CommandSpec: Equatable, Sendable {
    /// Stable identifier, e.g. `track.add`. Not stored in a song — a mapping stores a
    /// `ParameterAddress` — but the assistant's instructions name it, so never rename one.
    public let name: String
    /// Shown in the Undo menu: "Undo Add Track".
    public let title: String
    public let summary: String
    public let parameters: [ParameterSpec]
}

public struct ParameterSpec: Equatable, Sendable {
    public enum ValueType: String, Sendable {
        case string, number, integer, boolean, ticks, trackID, clipID, placementID, sceneID, mediaID, regionID, insertID
        case noteList, noteIDList, timeSignature, trackKind, mixerTarget, pointList, controlList
        case placementIDList, regionIDList
    }

    public let name: String
    public let type: ValueType
    public let summary: String
    public let isOptional: Bool

    public init(_ name: String, _ type: ValueType, _ summary: String, optional: Bool = false) {
        self.name = name
        self.type = type
        self.summary = summary
        self.isOptional = optional
    }
}

extension Command {
    public enum Kind: String, CaseIterable, Sendable {
        case renameProject, setTempo, setTimeSignature, setTempoChange, removeTempoChange, setTempoCurve
        case setTimeSignatureChange, removeTimeSignatureChange
        case setKeyRoot, setScale, setTuning, setConcertPitch, setSwing
        case addTrack, removeTrack, renameTrack, moveTrack, setTrackColor
        case setInstrumentParameter, loadInstrumentPreset, setInstrumentDevice, setInstrumentSample
        case setSamplerSlices
        case setInstrumentPlugin, setPluginState
        case addInsert, removeInsert, moveInsert, setInsertBypass, setInsertState, setInsertKeyInput
        case addMasterInsert, removeMasterInsert, moveMasterInsert, setMasterInsertBypass, setMasterInsertState
        case addMedia, removeMedia
        case setVolume, setPan, setSpatialPosition, setMute, setSolo, setSend, setOutput, setInput, setMonitor, setArpeggio, setNotation
        case mapMIDI, unmapMIDI, setAutomation
        case setModRoute, removeModRoute
        case createClip, createAudioClip, deleteClip, renameClip, setClipLength, setClipAudio
        case addNotes, updateNotes, removeNotes, setControls
        case placeClip, movePlacement, trimPlacementStart, removePlacement
        case placeAudio, moveRegion, trimRegionStart, trimRegion, removeRegion
        case placeVideo, splitRegion
        case splitPlacement, consolidatePlacements, consolidateRegions
        case setRegionFades, setRegionGain, setRegionWarp
        case setRegionWarpMode, setRegionTranspose
        case setRegionGrade
        case bakeRegion, revertRegionBake
        case addScene, removeScene, renameScene, setSlot
        case setInstrumentWavetable
        case setFilm
        case addMarker, renameMarker, moveMarker, removeMarker
        case setInstrumentSound
        case foldTake, compTake, removeTakeGroup
        case addFixture, patchFixture, renameFixture, removeFixture
        case addCue, setCue, removeCue, placeCue, removeCuePlacement
        case makePlacementUnique
        case placeSubtitles, setSubtitleText, setSubtitleTiming, removeSubtitle
        case setBodyTake, removeBodyTake
        case setClipWarp
    }

    public var kind: Kind {
        switch self {
        case .renameProject: .renameProject
        case .setTempo: .setTempo
        case .setTimeSignature: .setTimeSignature
        case .setTempoChange: .setTempoChange
        case .removeTempoChange: .removeTempoChange
        case .setTempoCurve: .setTempoCurve
        case .setTimeSignatureChange: .setTimeSignatureChange
        case .removeTimeSignatureChange: .removeTimeSignatureChange
        case .setKeyRoot: .setKeyRoot
        case .setScale: .setScale
        case .setTuning: .setTuning
        case .setConcertPitch: .setConcertPitch
        case .setSwing: .setSwing
        case .addTrack: .addTrack
        case .removeTrack: .removeTrack
        case .renameTrack: .renameTrack
        case .moveTrack: .moveTrack
        case .setTrackColor: .setTrackColor
        case .setInstrumentParameter: .setInstrumentParameter
        case .loadInstrumentPreset: .loadInstrumentPreset
        case .setInstrumentDevice: .setInstrumentDevice
        case .setInstrumentSample: .setInstrumentSample
        case .setSamplerSlices: .setSamplerSlices
        case .setInstrumentWavetable: .setInstrumentWavetable
        case .setInstrumentPlugin: .setInstrumentPlugin
        case .setPluginState: .setPluginState
        case .addInsert: .addInsert
        case .removeInsert: .removeInsert
        case .moveInsert: .moveInsert
        case .setInsertBypass: .setInsertBypass
        case .setInsertState: .setInsertState
        case .setInsertKeyInput: .setInsertKeyInput
        case .addMasterInsert: .addMasterInsert
        case .removeMasterInsert: .removeMasterInsert
        case .moveMasterInsert: .moveMasterInsert
        case .setMasterInsertBypass: .setMasterInsertBypass
        case .setMasterInsertState: .setMasterInsertState
        case .addMedia: .addMedia
        case .removeMedia: .removeMedia
        case .setVolume: .setVolume
        case .setPan: .setPan
        case .setSpatialPosition, .setSpatialAxis: .setSpatialPosition
        case .setMute: .setMute
        case .setSolo: .setSolo
        case .setSend: .setSend
        case .setOutput: .setOutput
        case .setInput: .setInput
        case .setMonitor: .setMonitor
        case .setArpeggio: .setArpeggio
        case .setNotation: .setNotation
        case .mapMIDI: .mapMIDI
        case .unmapMIDI: .unmapMIDI
        case .setAutomation: .setAutomation
        case .setModRoute: .setModRoute
        case .removeModRoute: .removeModRoute
        case .setBodyTake: .setBodyTake
        case .removeBodyTake: .removeBodyTake
        case .createClip: .createClip
        case .createAudioClip: .createAudioClip
        case .deleteClip: .deleteClip
        case .renameClip: .renameClip
        case .setClipLength: .setClipLength
        case .setClipAudio: .setClipAudio
        case .setClipWarp: .setClipWarp
        case .addNotes: .addNotes
        case .updateNotes: .updateNotes
        case .removeNotes: .removeNotes
        case .setControls: .setControls
        case .placeClip: .placeClip
        case .movePlacement: .movePlacement
        case .trimPlacementStart: .trimPlacementStart
        case .removePlacement: .removePlacement
        case .placeAudio: .placeAudio
        case .placeVideo: .placeVideo
        case .splitRegion: .splitRegion
        case .moveRegion: .moveRegion
        case .trimRegionStart: .trimRegionStart
        case .trimRegion: .trimRegion
        case .removeRegion: .removeRegion
        case .splitPlacement: .splitPlacement
        case .consolidatePlacements: .consolidatePlacements
        case .makePlacementUnique: .makePlacementUnique
        case .consolidateRegions: .consolidateRegions
        case .setRegionFades: .setRegionFades
        case .setRegionGain: .setRegionGain
        case .setRegionWarp: .setRegionWarp
        case .setRegionWarpMode: .setRegionWarpMode
        case .setRegionTranspose: .setRegionTranspose
        case .setRegionGrade: .setRegionGrade
        case .bakeRegion: .bakeRegion
        case .revertRegionBake: .revertRegionBake
        case .addScene: .addScene
        case .removeScene: .removeScene
        case .renameScene: .renameScene
        case .setSlot: .setSlot
        case .setFilm: .setFilm
        case .addMarker: .addMarker
        case .renameMarker: .renameMarker
        case .moveMarker: .moveMarker
        case .removeMarker: .removeMarker
        case .setInstrumentSound: .setInstrumentSound
        case .foldTake: .foldTake
        case .compTake: .compTake
        case .removeTakeGroup: .removeTakeGroup
        case .addFixture: .addFixture
        case .patchFixture: .patchFixture
        case .renameFixture: .renameFixture
        case .removeFixture: .removeFixture
        case .addCue: .addCue
        case .setCue: .setCue
        case .removeCue: .removeCue
        case .placeCue: .placeCue
        case .removeCuePlacement: .removeCuePlacement
        case .placeSubtitles: .placeSubtitles
        case .setSubtitleText: .setSubtitleText
        case .setSubtitleTiming: .setSubtitleTiming
        case .removeSubtitle: .removeSubtitle
        }
    }
}

public enum CommandCatalog {
    public static var all: [CommandSpec] {
        Command.Kind.allCases.map(spec(for:))
    }

    public static func spec(for kind: Command.Kind) -> CommandSpec {
        typealias P = ParameterSpec
        switch kind {
        case .renameProject:
            return CommandSpec(name: "project.rename", title: "Rename Song",
                               summary: "Gives the song a new name.",
                               parameters: [P("name", .string, "The new name.")])
        case .setTempo:
            return CommandSpec(name: "project.tempo", title: "Change Tempo",
                               summary: "Sets the song tempo in beats per minute (20–999).",
                               parameters: [P("bpm", .number, "Tempo in BPM.")])
        case .setTimeSignature:
            return CommandSpec(name: "project.timeSignature", title: "Change Time Signature",
                               summary: "Sets the time signature, for example 4/4 or 7/8.",
                               parameters: [P("timeSignature", .timeSignature, "Numerator 1–32, denominator 1, 2, 4, 8, 16 or 32.")])
        case .setTempoChange:
            return CommandSpec(name: "tempo.change.set", title: "Set Tempo Change",
                               summary: "From a position after the song start, plays at a new tempo until the next change. Replaces a change at the same position.",
                               parameters: [P("tick", .ticks, "Position in ticks (960 per quarter note), after 0."),
                                            P("bpm", .number, "Tempo in BPM (20–999).")])
        case .removeTempoChange:
            return CommandSpec(name: "tempo.change.remove", title: "Remove Tempo Change",
                               summary: "Removes the tempo change at a position.",
                               parameters: [P("tick", .ticks, "Position of the change in ticks.")])
        case .setTimeSignatureChange:
            return CommandSpec(name: "meter.change.set", title: "Set Time Signature Change",
                               summary: "From a bar line after the song start, counts bars in a new time signature until the next change. Replaces a change at the same position; refused off a bar line or when a later change would leave its bar line.",
                               parameters: [P("tick", .ticks, "Position of a bar line in ticks (960 per quarter note), after 0."),
                                            P("timeSignature", .timeSignature, "Numerator 1–32, denominator 1, 2, 4, 8, 16 or 32.")])
        case .removeTimeSignatureChange:
            return CommandSpec(name: "meter.change.remove", title: "Remove Time Signature Change",
                               summary: "Removes the time signature change at a position; refused when a later change would leave its bar line.",
                               parameters: [P("tick", .ticks, "Position of the change in ticks.")])
        case .setTempoCurve:
            return CommandSpec(name: "tempo.change.curve", title: "Set Tempo Curve",
                               summary: "How the tempo reaches a change: step (jumps on it) or linear (glides from the tempo before, arriving on it).",
                               parameters: [P("tick", .ticks, "Position of the change in ticks."),
                                            P("curve", .string, TempoCurve.allCases.map(\.rawValue).joined(separator: ", ") + ".")])
        case .setKeyRoot:
            return CommandSpec(name: "context.root", title: "Change Key",
                               summary: "Sets the key's root as a pitch class: 0 = C, 1 = C♯ … 11 = B. Writes no notes.",
                               parameters: [P("root", .integer, "Pitch class 0–11.")])
        case .setScale:
            return CommandSpec(name: "context.scale", title: "Change Scale",
                               summary: "Sets the song's scale. Writes no notes and does not yet constrain played notes; chromatic constrains nothing.",
                               parameters: [P("scale", .string, Scale.allCases.map(\.rawValue).joined(separator: ", ") + ".")])
        case .setTuning:
            return CommandSpec(name: "context.tuning", title: "Change Tone System",
                               summary: "Sets the tone system the song is tuned in, measured from the key's root.",
                               parameters: [P("id", .string, TuningSystem.library.map(\.id).joined(separator: ", ") + ".")])
        case .setConcertPitch:
            return CommandSpec(name: "context.concertPitch", title: "Change Concert Pitch",
                               summary: "Sets the A above middle C in hertz (400–480).",
                               parameters: [P("hertz", .number, "Concert pitch in Hz.")])
        case .setSwing:
            return CommandSpec(name: "context.swing", title: "Change Swing",
                               summary: "How late every second sixteenth note falls: 0 straight, 1 a full triplet feel.",
                               parameters: [P("amount", .number, "Swing 0–1.")])
        case .addTrack:
            return CommandSpec(name: "track.add", title: "Add Track",
                               summary: "Adds an instrument, audio or return track.",
                               parameters: [P("id", .trackID, "Identifier for the new track."),
                                            P("name", .string, "Track name."),
                                            P("kind", .trackKind, "instrument, audio or returnTrack."),
                                            P("index", .integer, "Position in the track list; appended when omitted.", optional: true)])
        case .removeTrack:
            return CommandSpec(name: "track.remove", title: "Delete Track",
                               summary: "Deletes a track with all its clips.",
                               parameters: [P("track", .trackID, "The track to delete.")])
        case .renameTrack:
            return CommandSpec(name: "track.rename", title: "Rename Track",
                               summary: "Gives a track a new name.",
                               parameters: [P("track", .trackID, "The track."), P("name", .string, "The new name.")])
        case .moveTrack:
            return CommandSpec(name: "track.move", title: "Move Track",
                               summary: "Moves a track to another position in the list.",
                               parameters: [P("track", .trackID, "The track."), P("toIndex", .integer, "New position, 0 is first.")])
        case .setTrackColor:
            return CommandSpec(name: "track.color", title: "Change Track Color",
                               summary: "Chooses one of the 12 track colors.",
                               parameters: [P("track", .trackID, "The track."), P("colorIndex", .integer, "Color 0–11.")])
        case .setInstrumentParameter:
            return CommandSpec(name: "instrument.parameter", title: "Change Sound",
                               summary: "Sets one value of an instrument track's built-in instrument, e.g. synth.cutoff in Hz.",
                               parameters: [P("track", .trackID, "An instrument track."),
                                            P("key", .string, "An instrument parameter key: "
                                                + InstrumentDevice.builtIn.flatMap(\.parameters).map(\.key.rawValue).joined(separator: ", ") + "."),
                                            P("value", .number, "The new value, within the parameter's range.")])
        case .loadInstrumentPreset:
            return CommandSpec(name: "instrument.preset", title: "Load Preset",
                               summary: "Replaces an instrument track's sound with a built-in preset.",
                               parameters: [P("track", .trackID, "An instrument track."),
                                            P("name", .string, "One of: " + InstrumentPreset.all.map(\.name).joined(separator: ", ") + ".")])
        case .setInstrumentDevice:
            return CommandSpec(name: "instrument.device", title: "Change Instrument",
                               summary: "Chooses the built-in instrument that plays an instrument track.",
                               parameters: [P("track", .trackID, "An instrument track."),
                                            P("device", .string, "One of: " + InstrumentDevice.choosable.map(\.rawValue).joined(separator: ", ") + "; plugin needs instrument.plugin first.")])
        case .setInstrumentSample:
            return CommandSpec(name: "instrument.sample", title: "Choose Sample",
                               summary: "Sets the audio file the sampler of an instrument track plays, or clears it.",
                               parameters: [P("track", .trackID, "An instrument track."),
                                            P("media", .mediaID, "A file in the song's media, or null to clear.")])
        case .setSamplerSlices:
            return CommandSpec(name: "instrument.slices", title: "Slice to Pads",
                               summary: "Cuts the sampler's file into up to 16 pads played by consecutive notes from 36, each from its start frame to the next one's; an empty list plays the file across the keys again.",
                               parameters: [P("track", .trackID, "An instrument track whose sampler has a file."),
                                            P("slices", .string, "Rising start frames of the file, at most 16, each with an optional tune (semitones) and reverse.")])
        case .setInstrumentWavetable:
            return CommandSpec(name: "instrument.wavetable", title: "Choose Wavetable",
                               summary: "Sets the audio file the synth's Wavetable engine is cut from, and into how many cycles, or clears it to play the built-in shapes.",
                               parameters: [P("track", .trackID, "An instrument track."),
                                            P("media", .mediaID, "A file in the song's media, or null to clear."),
                                            P("frames", .integer, "Cycles to cut, 2 … 64.", optional: true)])
        case .setInstrumentPlugin:
            return CommandSpec(name: "instrument.plugin", title: "Choose Plugin",
                               summary: "Plays an instrument track through an installed Audio Unit instrument, or clears it and returns to the synth.",
                               parameters: [P("track", .trackID, "An instrument track."),
                                            P("plugin", .string, "The component: type aumu, subtype, manufacturer, name, manufacturer name; null to clear.")])
        case .setPluginState:
            return CommandSpec(name: "instrument.pluginState", title: "Plugin Settings",
                               summary: "Stores the settings a track's plugin reported, so the song reopens with them. Written by the app, not typed.",
                               parameters: [P("track", .trackID, "A track with a plugin."),
                                            P("state", .string, "The plugin's saved state, at most 8 MB; null to forget it.")])
        case .addInsert:
            return CommandSpec(name: "insert.add", title: "Add Effect",
                               summary: "Adds an installed Audio Unit effect to a track's insert chain, before its fader and pan.",
                               parameters: [P("track", .trackID, "The track."),
                                            P("id", .insertID, "Identifier for the insert."),
                                            P("plugin", .string, "The component: type aufx, subtype, manufacturer, name, manufacturer name."),
                                            P("index", .integer, "Position in the chain; appended when omitted.", optional: true)])
        case .removeInsert:
            return CommandSpec(name: "insert.remove", title: "Remove Effect",
                               summary: "Removes an effect from a track's insert chain.",
                               parameters: [P("track", .trackID, "The track."), P("insert", .insertID, "The insert.")])
        case .moveInsert:
            return CommandSpec(name: "insert.move", title: "Move Effect",
                               summary: "Moves an effect to another position in a track's insert chain.",
                               parameters: [P("track", .trackID, "The track."), P("insert", .insertID, "The insert."),
                                            P("toIndex", .integer, "New position in the chain.")])
        case .setInsertBypass:
            return CommandSpec(name: "insert.bypass", title: "Bypass Effect",
                               summary: "Bypasses an effect, or turns it back on; it keeps its place and settings.",
                               parameters: [P("track", .trackID, "The track."), P("insert", .insertID, "The insert."),
                                            P("bypassed", .boolean, "True to bypass.")])
        case .setInsertState:
            return CommandSpec(name: "insert.state", title: "Effect Settings",
                               summary: "Stores the settings an effect reported, so the song reopens with them. Written by the app, not typed.",
                               parameters: [P("track", .trackID, "The track."), P("insert", .insertID, "The insert."),
                                            P("state", .string, "The effect's saved state, at most 8 MB; null to forget it.")])
        case .setInsertKeyInput:
            return CommandSpec(name: "insert.keyInput", title: "Key Input",
                               summary: "Lets another track's sound decide an effect's gain: the Compressor on a bass, keyed by the kick, makes room for it. The key is taken before that track's own effects and fader.",
                               parameters: [P("track", .trackID, "The track."), P("insert", .insertID, "The insert."),
                                            P("key", .trackID, "The track whose sound is the key; null for none.", optional: true)])
        case .addMasterInsert:
            return CommandSpec(name: "master.insert.add", title: "Add Master Effect",
                               summary: "Adds an effect to the master's insert chain, after the master fader — where a final limiter goes.",
                               parameters: [P("id", .insertID, "Identifier for the insert."),
                                            P("plugin", .string, "The component: type aufx, subtype, manufacturer, name, manufacturer name."),
                                            P("index", .integer, "Position in the chain; appended when omitted.", optional: true)])
        case .removeMasterInsert:
            return CommandSpec(name: "master.insert.remove", title: "Remove Master Effect",
                               summary: "Removes an effect from the master's insert chain.",
                               parameters: [P("insert", .insertID, "The insert.")])
        case .moveMasterInsert:
            return CommandSpec(name: "master.insert.move", title: "Move Master Effect",
                               summary: "Moves an effect to another position in the master's insert chain.",
                               parameters: [P("insert", .insertID, "The insert."),
                                            P("toIndex", .integer, "New position in the chain.")])
        case .setMasterInsertBypass:
            return CommandSpec(name: "master.insert.bypass", title: "Bypass Master Effect",
                               summary: "Bypasses a master effect, or turns it back on; it keeps its place and settings.",
                               parameters: [P("insert", .insertID, "The insert."), P("bypassed", .boolean, "True to bypass.")])
        case .setMasterInsertState:
            return CommandSpec(name: "master.insert.state", title: "Master Effect Settings",
                               summary: "Stores the settings a master effect reported, so the song reopens with them. Written by the app, not typed.",
                               parameters: [P("insert", .insertID, "The insert."),
                                            P("state", .string, "The effect's saved state, at most 8 MB; null to forget it.")])
        case .addMedia:
            return CommandSpec(name: "media.add", title: "Import Audio",
                               summary: "Records an audio file the app has copied into the song's Media folder.",
                               parameters: [P("file", .string, "The file: id, name, path inside Media/, frame count, sample rate.")])
        case .removeMedia:
            return CommandSpec(name: "media.remove", title: "Remove Audio",
                               summary: "Removes an audio file from the song; its regions go and samplers that played it fall silent.",
                               parameters: [P("media", .mediaID, "A file in the song's media.")])
        case .setVolume:
            return CommandSpec(name: "mixer.volume", title: "Change Volume",
                               summary: "Sets a fader level in dB (−144 is silence, +6 is the maximum).",
                               parameters: [P("target", .mixerTarget, "A track or the master."), P("db", .number, "Level in dB.")])
        case .setSpatialPosition:
            return CommandSpec(name: "object.position", title: "Place Spatial Object",
                               summary: "Sets an audio object's ADM polar position or restores stereo pan.",
                               parameters: [P("track", .trackID, "The audio or instrument track."),
                                            P("position", .string, "ADM azimuth, elevation and distance, or nil.")])
        case .setPan:
            return CommandSpec(name: "mixer.pan", title: "Change Pan",
                               summary: "Sets the stereo position from −1 (left) to +1 (right).",
                               parameters: [P("target", .mixerTarget, "A track or the master."), P("pan", .number, "Pan −1…+1.")])
        case .setMute:
            return CommandSpec(name: "mixer.mute", title: "Mute",
                               summary: "Mutes or unmutes a track.",
                               parameters: [P("track", .trackID, "The track."), P("muted", .boolean, "true to mute.")])
        case .setSolo:
            return CommandSpec(name: "mixer.solo", title: "Solo",
                               summary: "Solos or unsolos a track.",
                               parameters: [P("track", .trackID, "The track."), P("soloed", .boolean, "true to solo.")])
        case .setSend:
            return CommandSpec(name: "mixer.send", title: "Send",
                               summary: "Sets how much of a track goes into a return track, after its fader and pan; null removes the send.",
                               parameters: [P("track", .trackID, "The sending track (not a return)."),
                                            P("to", .trackID, "The return track."),
                                            P("db", .number, "Send level in dB, as on a fader; omit to remove.", optional: true)])
        case .setOutput:
            return CommandSpec(name: "mixer.output", title: "Track Output",
                               summary: "Plays a track on its own stereo pair of the audio interface, e.g. a channel on a DJ mixer, or back into the master.",
                               parameters: [P("track", .trackID, "The track."),
                                            P("channel", .integer, "First channel of the pair, 0-based and even, from 2 (outputs 3/4); omit for the master.", optional: true)])
        case .setInput:
            return CommandSpec(name: "track.input", title: "Track Input",
                               summary: "Chooses which input of the audio interface an audio track records from, or which pair.",
                               parameters: [P("track", .trackID, "The audio track."),
                                            P("channel", .integer, "The input, 0-based (0 is input 1); omit for the first.", optional: true),
                                            P("stereo", .boolean, "True records the input and the next one as left and right; false records the one input.")])
        case .setMonitor:
            return CommandSpec(name: "track.monitor", title: "Track Monitoring",
                               summary: "Chooses when an audio track plays its input through its channel strip.",
                               parameters: [P("track", .trackID, "The audio track."),
                                            P("mode", .string, "auto (while armed), in (always) or off. A track is heard only through wired headphones, an audio interface or a line output, never the device's own speaker, Bluetooth, AirPlay or HDMI; the device's own microphone only through wired headphones or an interface.")])
        case .setArpeggio:
            return CommandSpec(name: "track.arpeggio", title: "Arpeggiator",
                               summary: "Switches an instrument track's arpeggiator on or off and sets it: the notes the track holds — its clips and the keys played into it — play one after another on the song's grid. It never adds a note the player did not hold.",
                               parameters: [P("track", .trackID, "The instrument track."),
                                            P("on", .boolean, "true plays the notes arpeggiated; omit every setting to remove the arpeggiator.", optional: true),
                                            P("rate", .string, "quarter, eighth, sixteenth, thirtySecond, or one of them with Triplet.", optional: true),
                                            P("order", .string, "up, down, upDown, downUp, asPlayed or random.", optional: true),
                                            P("octaves", .integer, "1…4.", optional: true),
                                            P("gate", .number, "Share of each step a note sounds, 0.05…1.", optional: true),
                                            P("latch", .boolean, "Keys stay held until the next chord.", optional: true),
                                            P("seed", .integer, "The random order's seed.", optional: true)])
        case .setNotation:
            return CommandSpec(name: "track.notation", title: "Part Notation",
                               summary: "Sets how an instrument track is written in the score. It changes the page and the MusicXML file, never the sound.",
                               parameters: [P("track", .trackID, "The instrument track."),
                                            P("transposition", .integer, "Semitones from the written to the sounding note, −36…36: −2 for a B♭ clarinet. Omit both settings to remove them.", optional: true),
                                            P("staves", .string, "automatic, treble, bass, alto, tenor or grand.", optional: true)])
        case .mapMIDI:
            return CommandSpec(name: "midi.map", title: "Learn MIDI",
                               summary: "Makes a controller knob or fader move a parameter across its whole range.",
                               parameters: [P("control", .string, "Channel 0…15 and controller number 0…127."),
                                            P("target", .string, "The parameter address, e.g. track/<id>/mixer.volume.")])
        case .setAutomation:
            return CommandSpec(name: "automation.set", title: "Edit Automation",
                               summary: "Sets how a mixer or instrument parameter moves over the song: straight lines between points. No points removes the automation.",
                               parameters: [P("target", .string, "The parameter address, e.g. track/<id>/mixer.volume."),
                                            P("points", .pointList, "Points of tick and value, ticks rising, values in the parameter's range.")])
        case .setModRoute:
            return CommandSpec(name: "modulation.set", title: "Edit Modulation",
                               summary: "Makes a source (the body's heart rate, HRV, coherence or breath, an LFO, a macro or a MIDI controller) move a parameter by a depth, or changes the route with that id.",
                               parameters: [P("id", .string, "The route's identifier; a new one adds a route."),
                                            P("source", .string, "body.heartRate, body.hrv, body.coherence, body.breath, lfo.1, macro.1 or midi.cc.1."),
                                            P("target", .string, "The parameter address, e.g. track/<id>/mixer.volume."),
                                            P("depth", .number, "−1…1 of the parameter's travel."),
                                            P("curve", .string, "linear or square.", optional: true),
                                            P("polarity", .string, "unipolar (0…1) or bipolar (centered).", optional: true)])
        case .removeModRoute:
            return CommandSpec(name: "modulation.remove", title: "Remove Modulation",
                               summary: "Removes one modulation route.",
                               parameters: [P("id", .string, "The route's identifier.")])
        case .setBodyTake:
            return CommandSpec(name: "body.take.set", title: "Edit Body Take",
                               summary: "Keeps how one body source (the heart rate, HRV, coherence, breath or the phone's motion) moved while Record ran: stretches of song positions and values 0…1, with gaps where it was not measured, within an error the take states. Replaces that source's take.",
                               parameters: [P("take", .string, "The take: its source, on or off, the stated error (0–1 % of the source's travel) and its stretches of points, tick and value, ticks rising.")])
        case .removeBodyTake:
            return CommandSpec(name: "body.take.remove", title: "Delete Body Take",
                               summary: "Deletes the take of one body source.",
                               parameters: [P("source", .string, "The body source, e.g. body.breath.")])
        case .unmapMIDI:
            return CommandSpec(name: "midi.unmap", title: "Forget MIDI",
                               summary: "Stops a controller knob or fader moving anything.",
                               parameters: [P("control", .string, "Channel 0…15 and controller number 0…127.")])
        case .createClip:
            return CommandSpec(name: "clip.create", title: "New Clip",
                               summary: "Creates an empty MIDI clip on an instrument track.",
                               parameters: [P("track", .trackID, "An instrument track."),
                                            P("id", .clipID, "Identifier for the new clip."),
                                            P("name", .string, "Clip name."),
                                            P("length", .ticks, "Loop length in ticks (960 per quarter note).")])
        case .createAudioClip:
            return CommandSpec(name: "clip.createAudio", title: "New Audio Clip",
                               summary: "Creates a session loop on an audio track that plays part of a song file.",
                               parameters: [P("track", .trackID, "An audio track."),
                                            P("id", .clipID, "Identifier for the new clip."),
                                            P("name", .string, "Clip name."),
                                            P("length", .ticks, "Loop length in ticks (960 per quarter note)."),
                                            P("media", .mediaID, "A file in the song's media."),
                                            P("offset", .integer, "First frame of the file that plays.", optional: true),
                                            P("frames", .integer, "How many frames of the file play.")])
        case .deleteClip:
            return CommandSpec(name: "clip.delete", title: "Delete Clip",
                               summary: "Deletes a clip and every place it is used.",
                               parameters: [P("clip", .clipID, "The clip.")])
        case .renameClip:
            return CommandSpec(name: "clip.rename", title: "Rename Clip",
                               summary: "Gives a clip a new name.",
                               parameters: [P("clip", .clipID, "The clip."), P("name", .string, "The new name.")])
        case .setClipLength:
            return CommandSpec(name: "clip.length", title: "Change Clip Length",
                               summary: "Sets a clip's loop length in ticks without losing MIDI beyond its end.",
                               parameters: [P("clip", .clipID, "The clip."), P("length", .ticks, "New length in ticks.")])
        case .setClipAudio:
            return CommandSpec(name: "clip.audio", title: "Change Loop Points",
                               summary: "Sets which part of its file an audio clip plays in each pass of its loop.",
                               parameters: [P("clip", .clipID, "An audio clip."),
                                            P("offset", .integer, "First frame of the file that plays."),
                                            P("frames", .integer, "How many frames of the file play.")])
        case .setClipWarp:
            return CommandSpec(name: "clip.warp", title: "Set Clip Warp",
                               summary: "Sets whether an audio clip follows the song's tempo, keeping its pitch, and the tempo its file was played at (20 to 999 BPM).",
                               parameters: [P("clip", .clipID, "An audio clip."),
                                            P("nativeBPM", .number, "The tempo the file was played at."),
                                            P("followsTempo", .boolean, "True: the clip follows the song's tempo.")])
        case .addNotes:
            return CommandSpec(name: "notes.add", title: "Add Notes",
                               summary: "Adds notes to a MIDI clip.",
                               parameters: [P("clip", .clipID, "The clip."), P("notes", .noteList, "Notes with pitch, velocity, start and length.")])
        case .updateNotes:
            return CommandSpec(name: "notes.update", title: "Edit Notes",
                               summary: "Changes existing notes (move, resize, velocity), matched by id.",
                               parameters: [P("clip", .clipID, "The clip."), P("notes", .noteList, "The notes in their new form.")])
        case .removeNotes:
            return CommandSpec(name: "notes.remove", title: "Delete Notes",
                               summary: "Deletes notes from a MIDI clip.",
                               parameters: [P("clip", .clipID, "The clip."), P("notes", .noteIDList, "Ids of the notes to delete.")])
        case .setControls:
            return CommandSpec(name: "controls.set", title: "Edit Controllers",
                               summary: "Replaces a MIDI clip's pitch bends and controllers.",
                               parameters: [P("clip", .clipID, "The clip."),
                                            P("controls", .controlList, "Bends (0…16383) and controllers (0…119, value 0…127) with their start in ticks.")])
        case .placeClip:
            return CommandSpec(name: "arrangement.place", title: "Place Clip",
                               summary: "Puts a clip of a track on the arrangement timeline.",
                               parameters: [P("track", .trackID, "The track that owns the clip."),
                                            P("id", .placementID, "Identifier for the placement."),
                                            P("clip", .clipID, "The clip."),
                                            P("start", .ticks, "Position on the timeline in ticks.")])
        case .trimPlacementStart:
            return CommandSpec(name: "arrangement.trimStart", title: "Trim Clip Start",
                               summary: "Positions the left edge after trimming the clip, keeping take choices in song time.",
                               parameters: [P("track", .trackID, "The track."), P("placement", .placementID, "The placement."),
                                            P("start", .ticks, "New left edge in ticks.")])
        case .movePlacement:
            return CommandSpec(name: "arrangement.move", title: "Move Clip",
                               summary: "Moves a placed clip to a new position on the timeline.",
                               parameters: [P("track", .trackID, "The track."), P("placement", .placementID, "The placement."),
                                            P("start", .ticks, "New position in ticks.")])
        case .removePlacement:
            return CommandSpec(name: "arrangement.remove", title: "Remove Clip from Arrangement",
                               summary: "Removes a placed clip from the timeline; the clip itself stays.",
                               parameters: [P("track", .trackID, "The track."), P("placement", .placementID, "The placement.")])
        case .placeAudio:
            return CommandSpec(name: "audio.place", title: "Place Region",
                               summary: "Puts a whole audio file from the song's media on an audio track's timeline.",
                               parameters: [P("track", .trackID, "An audio track."),
                                            P("id", .regionID, "Identifier for the region."),
                                            P("media", .mediaID, "A file in the song's media."),
                                            P("start", .ticks, "Position on the timeline in ticks.")])
        case .placeVideo:
            return CommandSpec(name: "video.place", title: "Place Video Region",
                               summary: "Puts a whole video file from the song's media on a video track's timeline; the song's mix is its sound.",
                               parameters: [P("track", .trackID, "A video track."),
                                            P("id", .regionID, "Identifier for the region."),
                                            P("media", .mediaID, "A video file in the song's media."),
                                            P("start", .ticks, "Position on the timeline in ticks.")])
        case .splitRegion:
            return CommandSpec(name: "region.split", title: "Split",
                               summary: "Cuts an audio or video region in two where a tick sounds; both parts together play what it played.",
                               parameters: [P("track", .trackID, "The audio or video track."), P("region", .regionID, "The region."),
                                            P("at", .ticks, "Where the cut falls, inside the region, in ticks."),
                                            P("newID", .regionID, "Identifier for the second part.")])
        case .trimRegionStart:
            return CommandSpec(name: "audio.trimStart", title: "Trim Region Start",
                               summary: "Positions the left edge after trimming the region, keeping take choices in song time.",
                               parameters: [P("track", .trackID, "The track."), P("region", .regionID, "The region."),
                                            P("start", .ticks, "New left edge in ticks.")])
        case .moveRegion:
            return CommandSpec(name: "audio.move", title: "Move Region",
                               summary: "Moves an audio or video region to a new position on the timeline.",
                               parameters: [P("track", .trackID, "The audio track."), P("region", .regionID, "The region."),
                                            P("start", .ticks, "New position in ticks.")])
        case .trimRegion:
            return CommandSpec(name: "audio.trim", title: "Trim Region",
                               summary: "Chooses which part of the file an audio or video region plays, in frames of the file (a video's in 48 000 units per second).",
                               parameters: [P("track", .trackID, "The audio track."), P("region", .regionID, "The region."),
                                            P("offset", .integer, "First frame that plays."),
                                            P("length", .integer, "Frames that play, at least 1, ending at or before the file's end.")])
        case .setRegionFades:
            return CommandSpec(name: "audio.fades", title: "Set Region Fades",
                               summary: "Sets an audio region's fade-in and fade-out, in frames of its file, and the curve of each (linear, equalPower, exponential, sCurve). Both together fit in the region; 0 is no fade.",
                               parameters: [P("track", .trackID, "The audio track."), P("region", .regionID, "The region."),
                                            P("fadeIn", .integer, "Frames the region rises over from its start."),
                                            P("fadeOut", .integer, "Frames the region falls over to its end."),
                                            P("fadeInCurve", .string, "linear, equalPower, exponential or sCurve."),
                                            P("fadeOutCurve", .string, "linear, equalPower, exponential or sCurve.")])
        case .setRegionGain:
            return CommandSpec(name: "audio.gain", title: "Set Region Gain",
                               summary: "Sets an audio region's own level in dB, before the track's fader, from -60 to +24.",
                               parameters: [P("track", .trackID, "The audio track."), P("region", .regionID, "The region."),
                                            P("gainDB", .number, "The level in dB; 0 plays the file as it is.")])
        case .setRegionWarp:
            return CommandSpec(name: "audio.warp", title: "Set Region Warp",
                               summary: "Sets whether an audio region follows the song's tempo, keeping its pitch, and the tempo its file was played at (20 to 999 BPM).",
                               parameters: [P("track", .trackID, "The audio track."), P("region", .regionID, "The region."),
                                            P("nativeBPM", .number, "The tempo the file was played at."),
                                            P("followsTempo", .boolean, "True: the region follows the song's tempo.")])
        case .setRegionWarpMode:
            return CommandSpec(name: "audio.warpMode", title: "Set Warp Mode",
                               summary: "Sets how an audio region is stretched when it follows the song's tempo: beats (each attack copied once, on its beat), tones (one continuous stretch, pitch unchanged) or rePitch (faster or slower like a record, pitch with it).",
                               parameters: [P("track", .trackID, "The audio track."), P("region", .regionID, "The region."),
                                            P("mode", .string, "beats, tones or rePitch.")])
        case .setRegionTranspose:
            return CommandSpec(name: "audio.transpose", title: "Transpose Region",
                               summary: "Transposes an audio region in cents (100 to a semitone, -2400 to +2400) without changing its timing or length, whether it follows the song's tempo or not. 0 plays the file at its own pitch.",
                               parameters: [P("track", .trackID, "The audio track."), P("region", .regionID, "The region."),
                                            P("cents", .number, "The transposition in cents.")])
        case .setRegionGrade:
            return CommandSpec(name: "video.color", title: "Color",
                               summary: "Sets a video part's colour correction: exposure (EV, -3 to 3), contrast (0 to 2), saturation (0 to 2), temperature and tint (-1 to 1), and lift (-0.5 to 0.5), gamma (0.25 to 4) and gain (0 to 2) on the luma. The standard values show the file as it is.",
                               parameters: [P("track", .trackID, "The video track."), P("region", .regionID, "The video part."),
                                            P("grade", .string, "exposure, contrast, saturation, temperature, tint, lift, gamma, gain.")])
        case .bakeRegion:
            return CommandSpec(name: "audio.bake", title: "Pitch & Texture",
                               summary: "Points an audio region at a file the app rendered from its original with pitch correction (toward the key, notes moved by hand or both), a granular texture or both; the original stays in the song. Written by the app, not typed.",
                               parameters: [P("track", .trackID, "The audio track."), P("region", .regionID, "The region."),
                                            P("media", .string, "The rendered file: id, name, path inside Media/, frame count, sample rate."),
                                            P("bake", .string, "The original, its first frame and the settings.")])
        case .revertRegionBake:
            return CommandSpec(name: "audio.revertBake", title: "Revert to Original",
                               summary: "Points a baked audio region back at its original file, at the same stretch.",
                               parameters: [P("track", .trackID, "The audio track."), P("region", .regionID, "The region.")])
        case .removeRegion:
            return CommandSpec(name: "audio.remove", title: "Delete Region",
                               summary: "Removes an audio or video region from the timeline; the file stays in the song.",
                               parameters: [P("track", .trackID, "The audio track."), P("region", .regionID, "The region.")])
        case .splitPlacement:
            return CommandSpec(name: "arrangement.split", title: "Split Clip",
                               summary: "Cuts a placed clip in two at a position inside it. A note across the cut ends there and sounds again from it; both halves become clips of their own.",
                               parameters: [P("track", .trackID, "The track."), P("placement", .placementID, "The placement."),
                                            P("at", .ticks, "Song position of the cut in ticks, inside the placed clip."),
                                            P("head", .clipID, "Identifier for the clip before the cut."),
                                            P("tail", .clipID, "Identifier for the clip after the cut."),
                                            P("newPlacement", .placementID, "Identifier for the placement of the part after the cut.")])
        case .consolidatePlacements:
            return CommandSpec(name: "arrangement.consolidate", title: "Consolidate Clips",
                               summary: "Joins two or more placed clips of one track into one new clip that plays what they played.",
                               parameters: [P("track", .trackID, "The track."),
                                            P("placements", .placementIDList, "The placements to join, at least two."),
                                            P("clip", .clipID, "Identifier for the joined clip.")])
        case .makePlacementUnique:
            return CommandSpec(name: "arrangement.makeUnique", title: "Make Unique",
                               summary: "Gives a placed clip that also plays elsewhere (a linked copy) a clip of its own, a copy of the shared one; later edits stay with it.",
                               parameters: [P("track", .trackID, "The track."), P("placement", .placementID, "The placement."),
                                            P("clip", .clipID, "Identifier for the placement's own clip.")])
        case .consolidateRegions:
            return CommandSpec(name: "region.consolidate", title: "Join Regions",
                               summary: "Joins audio or video regions that are consecutive pieces of one file (as a split leaves them) into one. Overlapping or separate media needs a bounce and is refused.",
                               parameters: [P("track", .trackID, "The audio or video track."),
                                            P("regions", .regionIDList, "The regions to join, at least two.")])
        case .addScene:
            return CommandSpec(name: "scene.add", title: "Add Scene",
                               summary: "Adds a scene (a row of clip slots) to the session view.",
                               parameters: [P("id", .sceneID, "Identifier for the scene."),
                                            P("name", .string, "Scene name."),
                                            P("index", .integer, "Position; appended when omitted.", optional: true)])
        case .removeScene:
            return CommandSpec(name: "scene.remove", title: "Delete Scene",
                               summary: "Deletes a scene and empties its slots; the clips stay.",
                               parameters: [P("scene", .sceneID, "The scene.")])
        case .renameScene:
            return CommandSpec(name: "scene.rename", title: "Rename Scene",
                               summary: "Gives a scene a new name.",
                               parameters: [P("scene", .sceneID, "The scene."), P("name", .string, "The new name.")])
        case .setSlot:
            return CommandSpec(name: "session.slot", title: "Set Clip Slot",
                               summary: "Puts a clip into a track's slot in a scene, or empties the slot.",
                               parameters: [P("track", .trackID, "The track."), P("scene", .sceneID, "The scene."),
                                            P("clip", .clipID, "The clip; omit to empty the slot.", optional: true)])
        case .setInstrumentSound:
            return CommandSpec(name: "instrument.sound", title: "Compare Sound",
                               summary: "Sets a built-in instrument's whole sound at once: its preset name and every stored parameter value, as an A/B comparison takes it back.",
                               parameters: [P("track", .trackID, "The instrument track."), P("preset", .string, "The preset name."),
                                            P("values", .string, "Every stored value by parameter key.")])
        case .setFilm:
            return CommandSpec(name: "film.set", title: "Film Timing",
                               summary: "Sets the picture the song is written to: how it counts frames, the timecode at the song's start, and cue and hit points that keep their frame when the tempo changes. Omit every setting to remove it.",
                               parameters: [P("rate", .string, "Frames a second as a fraction: 25/1, 24000/1001, 30000/1001.", optional: true),
                                            P("dropFrame", .boolean, "Counts SMPTE drop-frame; 29.97 and 59.94 only.", optional: true),
                                            P("start", .integer, "The timecode frame at the song's first tick.", optional: true),
                                            P("points", .string, "Every point: frame after the song's start, name, and hit true or false.", optional: true)])
        case .addMarker:
            return CommandSpec(name: "marker.add", title: "Add Marker",
                               summary: "Puts a named marker on the timeline. One marker per position; exported as MIDI markers and WAV cue points.",
                               parameters: [P("tick", .ticks, "Position in ticks (960 per quarter note), from 0."),
                                            P("name", .string, "The marker's name.")])
        case .renameMarker:
            return CommandSpec(name: "marker.rename", title: "Rename Marker",
                               summary: "Gives the marker at a position a new name.",
                               parameters: [P("tick", .ticks, "The marker's position in ticks."), P("name", .string, "The new name.")])
        case .moveMarker:
            return CommandSpec(name: "marker.move", title: "Move Marker",
                               summary: "Moves the marker at one position to another where no marker stands.",
                               parameters: [P("from", .ticks, "The marker's position in ticks."),
                                            P("to", .ticks, "The new position in ticks.")])
        case .removeMarker:
            return CommandSpec(name: "marker.remove", title: "Delete Marker",
                               summary: "Removes the marker at a position.",
                               parameters: [P("tick", .ticks, "The marker's position in ticks.")])
        case .foldTake:
            return CommandSpec(name: "take.fold", title: "Fold Take",
                               summary: "Stacks a take (an audio region, or a placed clip on an instrument track) with the takes it overlaps as lanes of one take folder; it sounds over its whole span. Nothing to fold with changes nothing.",
                               parameters: [P("track", .trackID, "The audio or instrument track."),
                                            P("take", .string, "The region's or placement's identifier."),
                                            P("group", .string, "Identifier for a new folder, used when the take overlaps none, or only full ones.")])
        case .compTake:
            return CommandSpec(name: "take.comp", title: "Choose Take",
                               summary: "Chooses which take of a folder sounds over a stretch of the timeline. The takes stay as recorded; at a cut between two takes they cross over in 10 ms.",
                               parameters: [P("track", .trackID, "The track."), P("group", .string, "The take folder."),
                                            P("take", .string, "The take that sounds there."),
                                            P("start", .ticks, "Where the stretch begins, in ticks."),
                                            P("end", .ticks, "Where it ends, in ticks, after start.")])
        case .removeTakeGroup:
            return CommandSpec(name: "take.unfold", title: "Unfold Takes",
                               summary: "Dissolves a take folder: its takes stay on the track as plain regions or clips, and all of them sound.",
                               parameters: [P("track", .trackID, "The track."), P("group", .string, "The take folder.")])
        case .addFixture:
            return CommandSpec(name: "light.fixture.add", title: "Add Fixture",
                               summary: "Patches a light fixture of a generic profile (dimmer, RGB, RGBW, RGBA+UV, moving head, strobe) at a DMX universe and first channel. A patch whose channels overlap another fixture's is refused.",
                               parameters: [P("fixture", .string, "The fixture: id, name, profile, universe 1…64 and address 1…512.")])
        case .patchFixture:
            return CommandSpec(name: "light.fixture.patch", title: "Patch Fixture",
                               summary: "Moves a fixture to another universe and first channel. Refused where its channels would overlap another fixture's.",
                               parameters: [P("fixture", .string, "The fixture's identifier."), P("universe", .integer, "Universe 1…64."),
                                            P("address", .integer, "First DMX channel 1…512.")])
        case .renameFixture:
            return CommandSpec(name: "light.fixture.rename", title: "Rename Fixture",
                               summary: "Gives a fixture a new name.",
                               parameters: [P("fixture", .string, "The fixture's identifier."), P("name", .string, "The new name.")])
        case .removeFixture:
            return CommandSpec(name: "light.fixture.remove", title: "Remove Fixture",
                               summary: "Removes a fixture from the rig and its values from every cue.",
                               parameters: [P("fixture", .string, "The fixture's identifier.")])
        case .addCue:
            return CommandSpec(name: "light.cue.add", title: "Add Cue",
                               summary: "Adds a light cue: a snapshot of fixture values, or the song's own look, reached over a fade time.",
                               parameters: [P("cue", .string, "The cue: id, name, fade in seconds, look and values."),
                                            P("index", .integer, "Where in the cue list; omit for the end.", optional: true)])
        case .setCue:
            return CommandSpec(name: "light.cue.set", title: "Edit Cue",
                               summary: "Replaces a cue's name, fade time, look and fixture values.",
                               parameters: [P("cue", .string, "The cue with its id.")])
        case .removeCue:
            return CommandSpec(name: "light.cue.remove", title: "Delete Cue",
                               summary: "Removes a cue and every place on the timeline where it starts.",
                               parameters: [P("cue", .string, "The cue's identifier.")])
        case .placeCue:
            return CommandSpec(name: "light.cue.place", title: "Place Cue",
                               summary: "Starts a cue at a position on the timeline; it fades in from what was showing. One cue per position.",
                               parameters: [P("cue", .string, "The cue's identifier."), P("tick", .ticks, "Position in ticks, from 0.")])
        case .removeCuePlacement:
            return CommandSpec(name: "light.cue.unplace", title: "Remove Cue From Timeline",
                               summary: "Removes the cue that starts at a position on the timeline; the cue stays in the list.",
                               parameters: [P("tick", .ticks, "The position in ticks.")])
        case .placeSubtitles:
            return CommandSpec(name: "subtitle.place", title: "Add Subtitles",
                               summary: "Puts subtitles on the timeline, each with its start, end and one or two lines of text; subtitles they overlap are replaced.",
                               parameters: [P("cues", .string, "The subtitles: id, start and end in ticks, text.")])
        case .setSubtitleText:
            return CommandSpec(name: "subtitle.text", title: "Edit Subtitle",
                               summary: "Gives a subtitle new text: at most two lines of 42 characters.",
                               parameters: [P("cue", .string, "The subtitle's identifier."), P("text", .string, "The new text.")])
        case .setSubtitleTiming:
            return CommandSpec(name: "subtitle.timing", title: "Move Subtitle",
                               summary: "Sets where a subtitle appears and disappears. Subtitles never overlap.",
                               parameters: [P("cue", .string, "The subtitle's identifier."),
                                            P("start", .ticks, "Where it appears, in ticks."),
                                            P("end", .ticks, "Where it disappears, in ticks, after start.")])
        case .removeSubtitle:
            return CommandSpec(name: "subtitle.remove", title: "Delete Subtitle",
                               summary: "Removes a subtitle from the timeline.",
                               parameters: [P("cue", .string, "The subtitle's identifier.")])
        }
    }
}
