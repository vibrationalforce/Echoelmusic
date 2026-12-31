import XCTest
@testable import EchoelCore

/// The names and positions a song file stores still mean what an earlier build meant by them
/// (ultra-audit C5). Measured 2026-10-20: the song file is the only thing Echoel writes —
/// `ProjectCodec` is the one encoder — so these are the names to freeze. The catalog's command
/// names, the Swift case names of `Command` and the assistant's tool names are stored nowhere
/// and are not frozen here; the day one of them is written to disk, it joins this file in the
/// same commit.
///
/// Two kinds of freeze. A NAME (a scale, a track kind, a parameter key) is never renamed. A
/// POSITION is stored too: an automation lane or a MIDI mapping on the scale, the tone system or
/// the synth waveform stores the INDEX of the choice, so a new choice goes at the end of its list
/// and never in the middle. Each list is compared whole and in order, so a new name fails here
/// until it is added — at the end.
final class StoredNamesTests: XCTestCase {
    private let scales = ["chromatic", "major", "minor", "dorian", "phrygian", "lydian", "mixolydian", "locrian",
                          "harmonicMinor", "melodicMinor", "majorPentatonic", "minorPentatonic", "blues", "wholeTone",
                          // The earlier app's other 43, appended in its order and under its names (TH-4, 2026-11-27).
                          "lydianDominant", "altered", "bebopDominant", "bluesMajor", "diminishedWholeHalf",
                          "diminishedHalfWhole", "phrygianDominant", "harmonicMajor", "hungarianMinor", "doubleHarmonic",
                          "neapolitanMinor", "neapolitanMajor", "romanianMinor", "persian", "hirajoshi", "iwato", "insen",
                          "yo", "inSakura", "egyptian", "pelog", "enigmatic", "prometheus", "augmented", "tritone",
                          "hungarianMajor", "bebopMajor", "majorLocrian", "lydianAugmented", "spanishEightTone", "kumoi",
                          "messiaen3", "messiaen4", "messiaen5", "messiaen6", "messiaen7", "marwa", "purvi", "todi",
                          "malkauns", "charukeshi", "hamsadhwani", "shanmukhapriya"]
    private let toneSystems = ["edo12", "edo24", "edo19", "edo31", "just-major", "just-minor", "pythagorean",
                               "meantone-quarter", "maqam-rast", "maqam-bayati", "maqam-hijaz", "gamelan-slendro",
                               "gamelan-pelog", "hirajoshi", "bohlen-pierce", "archytas-diatonic",
                               "ptolemy-intense-diatonic"]
    private let synthKeys = ["synth.waveform", "synth.cutoff", "synth.resonance", "synth.filterAmount",
                             "synth.filterDecay", "synth.attack", "synth.decay", "synth.sustain", "synth.release",
                             "synth.level", "synth.engine", "synth.character", "synth.filter", "synth.vibrato",
                             "synth.slide", "synth.accent",
                             "synth.textureRule", "synth.textureDensity", "synth.textureRate", "synth.textureSeed",
                             "synth.ddspProfile", "synth.onsetSoftness"]
    // The kit's sound appended after its level (EchoelTools A11, 2026-11-04).
    private let drumsKeys = ["drums.level", "drums.kickGlide", "drums.hatModel", "drums.tomModel", "drums.kick.tune", "drums.kick.decay", "drums.kick.level", "drums.snare.tune", "drums.snare.decay", "drums.snare.level", "drums.clap.tune", "drums.clap.decay", "drums.clap.level", "drums.lowTom.tune", "drums.lowTom.decay", "drums.lowTom.level", "drums.highTom.tune", "drums.highTom.decay", "drums.highTom.level", "drums.closedHat.tune", "drums.closedHat.decay", "drums.closedHat.level", "drums.openHat.tune", "drums.openHat.decay", "drums.openHat.level", "drums.crash.tune", "drums.crash.decay", "drums.crash.level", "drums.kickModel", "drums.snareModel", "drums.clapModel", "drums.sideStick", "drums.rim.tune", "drums.rim.decay", "drums.rim.level", "drums.cowbell.tune", "drums.cowbell.decay", "drums.cowbell.level", "drums.clave.tune", "drums.clave.decay", "drums.clave.level", "drums.midTomNotes", "drums.rideNotes", "drums.midTom.tune", "drums.midTom.decay", "drums.midTom.level", "drums.ride.tune", "drums.ride.decay", "drums.ride.level", "drums.percussionNotes"]
    private let samplerKeys = ["sampler.root", "sampler.attack", "sampler.release", "sampler.level", "sampler.mode"]

    func testFactoryNumbersAndTheNamesAHostStores() {
        XCTAssertEqual(EffectFactorySlot.allCases.map(\.rawValue), [0, 1, 2, 3])
        let names = [
            "equalizer": "Low Cut",
            "compressor": "Gentle Peaks",
            "delay": "Short Echo",
            "reverb": "Small Room",
            "chorus": "Slow Motion",
            "phaser": "Slow Sweep",
            "flanger": "Fast Sweep",
            "limiter": "Bus Lift",
            "saturation": "Soft Colour",
            "tremolo": "Slow Pulse",
            "bitcrusher": "Coarse Steps",
            "tape": "Soft Drift",
            "stereoWidth": "Narrow Field",
            "ringModulator": "Low Ring",
            "frequencyShifter": "Small Shift",
            "pitchCorrection": "Slow Correction",
            "harmonizer": "Diatonic Thirds",
            "granular": "Short Grains",
            "formantFilter": "Open Vowel",
            "transientDesigner": "Soft Attack",
            "midSide": "Narrow Sides",
            "multibandCompressor": "Low Bass Split",
            "dynamicEQ": "Low Mid Focus",
            "multibandClipper": "Driven Bands",
            "deEsser": "Upper Sibilance",
            "duck": "Slow Swell",
            "envelopeFollower": "Slow Tracking",
            "harmonics": "Even Colour",
            "whirltool": "Dark Sweep",
            "tubeStage": "Valve Colour",
            "multibandLimiter": "Low Band Control",
            "granularFreeze": "Fine Grains",
            "busCompressor": "Gentle Glue",
            "tubeEQ": "Low Shelf Lift",
            "valveCompressor": "Light Compression",
            "consoleChannel": "Low Cut",
            "liveEQ": "Bass Lift",
            "deepmasterLive": "Live Headroom",
        ]
        let pairs = [
            "equalizer": ["Lead Clarity", "Warm Drum Bus"],
            "compressor": ["Intimate Lead", "Parallel Breaks"],
            "delay": ["Single Slap", "Dub 3/16 at 150"],
            "reverb": ["Vocal Plate", "Drum Booth"],
            "chorus": ["Lead Double", "Glass Choir"],
            "phaser": ["Slow Rhodes", "Acid Carousel"],
            "flanger": ["Wide Tape Flange", "Hollow Breaks"],
            "limiter": ["Vocal Peak Catch", "Drum Bus Guard"],
            "saturation": ["Soft Vocal Edge", "Parallel Bass Grit"],
            "tremolo": ["Slow Auto Pan", "Pulse 16ths at 150"],
            "bitcrusher": ["Sampler Dust", "Broken Hats"],
            "tape": ["Steady Reel", "Worn Backing Vox"],
            "stereoWidth": ["Mono Check", "Open Doubles"],
            "ringModulator": ["Uneven Pulse", "Bronze Snare"],
            "frequencyShifter": ["Slow Beat", "Falling Metal"],
            "pitchCorrection": ["Chromatic Touch", "Chromatic Snap"],
            "harmonizer": ["Octave Shadow", "Wide Octave Pair"],
            "granular": ["Vocal Halo", "Dub Fragments"],
            "formantFilter": ["Velvet Ooh", "Talking Lead"],
            "transientDesigner": ["Tight Snare", "Soft Plucks"],
            "midSide": ["Club Low End", "Air Around Lead"],
            "multibandCompressor": ["Steady Sub", "Vocal Stack"],
            "dynamicEQ": ["Close Mic Repair", "Kick Resonance"],
            "multibandClipper": ["Rounded Kick", "Snare Grain"],
            "deEsser": ["Soft Sh Sounds", "Bright S Control"],
            "duck": ["Kick Pocket", "Eighth Note Swell"],
            "envelopeFollower": ["Kick Trigger", "Vocal Phrase"],
            "harmonics": ["Vocal Body", "Bass Translation"],
            "whirltool": ["Acid Steps", "Tape Vault"],
            "tubeStage": ["Velvet Lead", "Drum Parallel"],
            "multibandLimiter": ["Sub Peak Catch", "Cymbal Tamer"],
            "granularFreeze": ["Cloud Bed", "Crystal Flecks"],
            "busCompressor": ["Mix Cohesion", "Drum Weight"],
            "tubeEQ": ["Kick Foundation", "Silk Presence"],
            "valveCompressor": ["Silk Lead", "Parallel Bass"],
            "consoleChannel": ["Close Vocal", "Breakbeat Desk"],
            "liveEQ": ["Stage Vocal", "Make Room for Voice"],
            "deepmasterLive": ["Club Floor", "Acoustic Stage"],
        ]
        for effect in StandardEffect.allCases where effect != .squish && effect != .deepmaster {
            XCTAssertEqual(EffectFactorySlot.initial.name(for: effect), "Initial")
            XCTAssertEqual(EffectFactorySlot.variation.name(for: effect), names[effect.rawValue])
            let added = [EffectFactorySlot.studioA.name(for: effect), EffectFactorySlot.studioB.name(for: effect)]
            XCTAssertEqual(added, pairs[effect.rawValue], effect.title)
        }
    }

    func testEveryStoredNameStillReadsAsTheSameThing() {
        XCTAssertEqual(Scale.allCases.map(\.rawValue), scales, "never rename or reorder; a new scale goes at the end")
        XCTAssertEqual(TuningSystem.library.map(\.id), toneSystems, "never rename or reorder; a new one goes at the end")
        XCTAssertEqual(TrackKind.allCases.map(\.rawValue), ["instrument", "audio", "returnTrack", "video"])
        // A media file names its kind from format 4 on; absent is audio.
        XCTAssertEqual(MediaKind.allCases.map(\.rawValue), ["audio", "video"])
        XCTAssertEqual(MonitorMode.allCases.map(\.rawValue), ["auto", "in", "off"])
        // A tempo change stores how the tempo reaches it by name; absent is a step (W13b).
        XCTAssertEqual(TempoCurve.allCases.map(\.rawValue), ["step", "linear"])
        // A region stores its fade curves by name; absent is linear (AUD-2).
        XCTAssertEqual(FadeCurve.allCases.map(\.rawValue), ["linear", "equalPower", "exponential", "sCurve"])
        // A region stores its warp mode by name; absent is tones (W-3).
        XCTAssertEqual(WarpMode.allCases.map(\.rawValue), ["beats", "tones", "rePitch"])
        // A take folder stores its fields by these names (Recovery 4); it names its takes by id.
        let folder = TakeGroup(takes: [UUID(), UUID()], comp: [CompSegment(start: 0, end: 960, take: UUID())])
        if let data = try? JSONEncoder().encode(folder),
           let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            XCTAssertEqual(Set(stored.keys), ["id", "takes", "comp"])
            XCTAssertEqual(Set(((stored["comp"] as? [[String: Any]])?.first ?? [:]).keys), ["start", "end", "take"])
        } else {
            XCTFail("a take folder encodes")
        }
        // A region's bake stores its fields by these names (W3); it names its original by id.
        // The pitch editor's moved notes sit inside the correction (2026-12-04).
        let moved = RegionBaking.PitchCorrection(notes: [.init(start: 0, length: 1, cents: 100)])
        let bake = RegionBaking(source: MediaID(), sourceOffset: 0, pitchCorrection: moved, texture: .init())
        if let data = try? JSONEncoder().encode(bake),
           let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            XCTAssertEqual(Set(stored.keys), ["source", "sourceOffset", "pitchCorrection", "texture"])
            let correction = stored["pitchCorrection"] as? [String: Any] ?? [:]
            XCTAssertEqual(Set(correction.keys), ["strength", "retune", "notes"])
            XCTAssertEqual(Set(((correction["notes"] as? [[String: Any]])?.first ?? [:]).keys), ["start", "length", "cents"])
            XCTAssertEqual(Set((stored["texture"] as? [String: Any] ?? [:]).keys), ["size", "density", "scatter", "pitch", "seed"])
        } else {
            XCTFail("a bake encodes")
        }
        // A video part's colour correction stores its values by these names (COLOR).
        if let data = try? JSONEncoder().encode(ColorGrade(exposure: 1)),
           let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            XCTAssertEqual(Set(stored.keys), ["exposure", "contrast", "saturation", "temperature", "tint", "lift", "gamma", "gain"])
        } else {
            XCTFail("a colour correction encodes")
        }
        // A subtitle stores its fields by these names (SUBS).
        if let data = try? JSONEncoder().encode(SubtitleCue(start: 0, end: 960, text: "Hello")),
           let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            XCTAssertEqual(Set(stored.keys), ["id", "start", "end", "text"])
        } else {
            XCTFail("a subtitle encodes")
        }
        // A body take stores its fields by these names (body recording BR-2, format 5), its source
        // by the name a route stores (below), each stretch as its ticks and its values in two lists,
        // and a song keeps its takes under `bodyTakes`.
        let take = BodyTake(source: .breath, runs: [BodyTake.Run(points: [BodyTake.Point(tick: 0, value: 0.5),
                                                                          BodyTake.Point(tick: 32, value: 0.75)])])
        if let data = try? JSONEncoder().encode(take),
           let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            XCTAssertEqual(Set(stored.keys), ["source", "enabled", "tolerance", "runs"])
            XCTAssertEqual(stored["source"] as? String, "body.breath")
            let run = (stored["runs"] as? [[String: Any]])?.first ?? [:]
            XCTAssertEqual(Set(run.keys), ["ticks", "values"])
            XCTAssertEqual((run["ticks"] as? [Any])?.compactMap { (tick: Any) -> Int? in tick as? Int }, [0, 32])
            XCTAssertEqual((run["values"] as? [Any])?.compactMap { (value: Any) -> Double? in value as? Double }, [0.5, 0.75])
        } else {
            XCTFail("a body take encodes")
        }
        var taken = Project()
        taken.bodyTakes = [take]
        if let data = try? ProjectCodec.encode(taken),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            XCTAssertEqual((root["bodyTakes"] as? [[String: Any]])?.count, 1)
        } else {
            XCTFail("a song with a body take encodes")
        }
        // A light show stores its fixture profiles, the attributes of a cue's values and a cue's
        // look by name, and every field by these keys (CUES); a new profile or attribute goes at the end.
        XCTAssertEqual(FixtureProfile.allCases.map(\.rawValue), ["dimmer", "rgb", "rgbw", "rgbaUV", "movingHead", "strobe"])
        XCTAssertEqual(LightAttribute.allCases.map(\.rawValue),
                       ["dimmer", "red", "green", "blue", "white", "amber", "uv", "pan", "tilt"])
        XCTAssertEqual(LightCue.songLook, "song")
        XCTAssertEqual(LightCue.weaveLook, "weave")
        let rigFixture = PatchedFixture(name: "Wash", profile: .rgb, universe: 1, address: 1)
        let light = Lighting(fixtures: [rigFixture],
                             cues: [LightCue(name: "Cue 1", fade: 1, look: LightCue.songLook,
                                             values: [CueFixtureValues(fixture: rigFixture.id, values: ["red": 1])])],
                             placements: [])
        if let data = try? JSONEncoder().encode(light),
           let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            XCTAssertEqual(Set(stored.keys), ["fixtures", "cues", "placements"])
            XCTAssertEqual(Set(((stored["fixtures"] as? [[String: Any]])?.first ?? [:]).keys),
                           ["id", "name", "profile", "universe", "address"])
            let cue = (stored["cues"] as? [[String: Any]])?.first ?? [:]
            XCTAssertEqual(Set(cue.keys), ["id", "name", "fade", "look", "values"])
            XCTAssertEqual(Set(((cue["values"] as? [[String: Any]])?.first ?? [:]).keys), ["fixture", "values"])
        } else {
            XCTFail("a light show encodes")
        }
        if let data = try? JSONEncoder().encode(CuePlacement(tick: 0, cue: CueID())),
           let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            XCTAssertEqual(Set(stored.keys), ["tick", "cue"])
        } else {
            XCTFail("a placed cue encodes")
        }
        // A track's arpeggiator stores its rate and order by name; absent is no arpeggiator (EDIT-2).
        XCTAssertEqual(ArpRate.allCases.map(\.rawValue), ["quarter", "eighth", "sixteenth", "thirtySecond", "quarterTriplet",
                                                         "eighthTriplet", "sixteenthTriplet", "thirtySecondTriplet"])
        XCTAssertEqual(ArpOrder.allCases.map(\.rawValue), ["up", "down", "upDown", "downUp", "asPlayed", "random"])
        // A modulation route stores its source, curve and polarity by name (W2).
        XCTAssertEqual(ModulationSource.allCases.map(\.rawValue),
                       ["body.heartRate", "body.hrv", "body.coherence", "body.breath", "lfo.1", "macro.1", "midi.cc.1",
                        // The phone's own motion (Recovery 9), added at the end inside format 4.
                        "body.motion.tiltX", "body.motion.tiltY", "body.motion.rotation", "body.motion.energy",
                        // The Weave's bar value, added at the end inside format 4 (2026-11-06).
                        "weave.1",
                        // The Envelope Follower's level, added at the end inside format 4 (2026-12-03).
                        "envelope.1"])
        for curve in ["linear", "square"] { XCTAssertNotNil(ModulationRoute.Curve(rawValue: curve), curve) }
        for polarity in ["unipolar", "bipolar"] { XCTAssertNotNil(ModulationRoute.Polarity(rawValue: polarity), polarity) }
        for device in ["synth", "drums", "sampler", "plugin"] {
            XCTAssertNotNil(InstrumentDevice(rawValue: device), device)
        }
        XCTAssertEqual(SynthParameter.all.map(\.key.rawValue), synthKeys, "a new synth parameter goes at the end")
        XCTAssertEqual(SynthParameter.waveform.choices, ["Sine", "Saw", "Square", "Triangle"],
                       "a lane stores the waveform's index")
        XCTAssertEqual(SynthParameter.engine.choices, ["Classic", "Supersaw", "FM", "Sub", "Morph", "Mallet", "DDSP", "Choir",
                                                       "Pluck", "Wavetable", "Texture"],
                       "a lane stores the engine's index; a new engine goes at the end")
        XCTAssertEqual(SynthParameter.filter.choices, ["Clean", "Ladder"], "a lane stores the filter's index")
        XCTAssertEqual(SynthParameter.textureRule.choices, ["90", "30", "110", "150", "184", "45", "73", "105"],
                       "a lane stores the rule's index; a new rule goes at the end")
        XCTAssertEqual(SynthParameter.ddspProfile.choices.count, 10,
                       "a lane stores the profile's index; a new profile goes at the end")
        XCTAssertEqual(SynthParameter.ddspProfile.choices.first, "Character", "index 0 is the sound before profiles")
        // The drums' and the sampler's values are stored too (P1 A5); the order is also their
        // plugin's parameter address, which a host session saves.
        XCTAssertEqual(InstrumentDevice.drums.parameters.map(\.key.rawValue), drumsKeys, "a new row goes at the end")
        XCTAssertEqual(InstrumentDevice.sampler.parameters.map(\.key.rawValue), samplerKeys, "a new row goes at the end")
        XCTAssertEqual(SynthParameter.samplerMode.choices, ["Gate", "One-shot"], "the song stores the mode's index")
        XCTAssertEqual(SynthParameter.drumsHatModel.choices, ["Noise", "Metal"], "the song stores the hats' index")
        XCTAssertEqual(SynthParameter.drumsTomModel.choices, ["Sine", "Modal"], "the song stores the toms' index")
        XCTAssertEqual(SynthParameter.drumsKickModel.choices, ["Sine", "Punch"], "the song stores the kick's index")
        XCTAssertEqual(SynthParameter.drumsSnareModel.choices, ["Noise", "Shell"], "the song stores the snare's index")
        XCTAssertEqual(SynthParameter.drumsClapModel.choices, ["Noise", "Hands"], "the song stores the clap's index")
        XCTAssertEqual(SynthParameter.drumsSideStick.choices, ["Clap", "Rim"], "the song stores note 37's index")
        XCTAssertEqual(SynthParameter.drumsMidTomNotes.choices, ["High Tom", "Mid Tom"], "the song stores notes 47 and 48's index")
        XCTAssertEqual(SynthParameter.drumsRideNotes.choices, ["Crash", "Ride"], "the song stores notes 51, 53 and 59's index")
        XCTAssertEqual(SynthParameter.drumsPercussionNotes.choices, ["Silent", "Cowbell, Clave"], "the song stores notes 56 and 75's index")
        // A harmonizer voice is an indexed parameter of its insert: the song stores the index.
        XCTAssertEqual(HarmonyInterval.allCases.map(\.semitones),
                       [nil, -12, -9, -8, -7, -5, -4, -3, 0, 3, 4, 5, 7, 8, 9, 12], "a new interval goes at the end")
        // The harmonizer's style is the insert's last indexed parameter (VOX): the song stores its index.
        XCTAssertEqual(HarmonyKeySource.allCases.map(\.rawValue), [0, 1])
        XCTAssertEqual(HarmonyKeySource.allCases.map(\.title), ["Song", "Own"])
        XCTAssertEqual(HarmonyKeyParameter.allCases.map(\.rawValue), ["keySource", "key", "scale"])
        XCTAssertEqual(HarmonyStyle.allCases.map(\.title),
                       ["Free", "Organum", "Organum at the Fourth", "Fauxbourdon", "Diatonic Thirds", "Ison"],
                       "a new style goes at the end")
        // A saved insert names its effect's component — the subtype and the name, never the case's
        // position — so a standard effect's id is never changed; a new effect adds its own at the end.
        XCTAssertEqual(StandardEffect.allCases.map(\.component.subtype),
                       ["eEQ5", "eCmp", "eDly", "eRvb", "eCho", "ePhs", "eFlg", "eLim", "eSat", "eTrm", "eBit", "eTap",
                        "eWid", "eRng", "eFsh", "eTun", "eHrm", "eGrn", "eFmt", "eTrn", "eMSd", "eMbc", "eDEQ", "eMCl", "eDes", "eSqh", "eDpm", "eDck", "eEnv", "eHmc", "eWhl", "eTub", "eGFr", "eBus", "eTEq", "eVCp", "eCon", "eMbL", "eLEQ", "eDpL"].map(PluginComponent.code),
                       "never change a standard effect's id; a new effect goes at the end")
    }

    func testGranularFreezeReopensByItsStoredComponent() throws {
        let effect = try XCTUnwrap(StandardEffect(rawValue: "granularFreeze"))
        XCTAssertEqual(effect.extensionComponent.subtype, PluginComponent.code("xGFr"))
        XCTAssertEqual(StandardEffect(extensionComponent: effect.extensionComponent), effect)
        var song = Project()
        try Command.addMasterInsert(id: InsertID(), plugin: effect.component, index: nil).apply(to: &song)
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(song))
        let component = try XCTUnwrap(reopened.masterInserts.first?.plugin)
        XCTAssertEqual(component.displayName, "Granular Freeze")
        XCTAssertEqual(StandardEffect(component: component), effect)
    }

    /// A track stores the name of the preset it was loaded from, and the Sound page shows it. Only
    /// the name is stored, never a position, and the song keeps its own values, so the order is
    /// free and a value may be retuned — only the "edited" mark reads the values back through the
    /// name, and a song that loaded the old value then reads as edited from today's preset, which
    /// it is. A renamed preset would leave every earlier song showing a sound the menu no longer
    /// offers, so a name stays.
    func testEveryStoredPresetNameStillNamesAPreset() {
        let names = ["Init", "Pluck", "Warm Pad", "Sub Bass", "Square Lead", "Soft Keys", "Choir Ah", "Choir Oo", "Low Chant",
                     "Reese Bass", "808 Glide", "Cell Texture", "Pocket Pulse"]
        XCTAssertEqual(Set(InstrumentPreset.all.map(\.name)), Set(names), "never rename a preset; add a new one here")
        XCTAssertEqual(InstrumentSettings().preset, InstrumentPreset.initial.name)
    }

    /// A lane point or a mapped controller stored as index `i` sets the same scale and the same
    /// tone system it set when it was written.
    func testAStoredChoiceIndexStillChoosesTheSameScaleAndToneSystem() throws {
        for (index, name) in scales.enumerated() {
            var project = Project()
            try XCTUnwrap(Command.setParameter(.scale, to: Double(index))).apply(to: &project)
            XCTAssertEqual(project.context.scale.rawValue, name)
            XCTAssertEqual(project.value(of: .scale), Double(index))
        }
        for (index, id) in toneSystems.enumerated() {
            var project = Project()
            try XCTUnwrap(Command.setParameter(.tuning, to: Double(index))).apply(to: &project)
            XCTAssertEqual(project.context.tuning, id)
            XCTAssertEqual(project.value(of: .tuning), Double(index))
        }
    }

    /// Every key a mapping or a lane can name still finds its parameter: the song's own, the
    /// mixer's on the master and on a track, a send, every synth parameter, and both plugin forms.
    func testEveryStoredParameterKeyStillFindsItsParameter() throws {
        var project = Project()
        let keys = TrackID(), room = TrackID()
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.addTrack(id: room, name: "Room", kind: .returnTrack, index: nil).apply(to: &project)
        try Command.setSend(track: keys, to: room, db: -6).apply(to: &project)
        func finds(_ owner: ParameterAddress.Owner, _ key: String, line: UInt = #line) {
            XCTAssertNotNil(project.descriptor(for: ParameterAddress(owner, ParameterKey(rawValue: key))),
                            "\(owner) \(key)", line: line)
        }
        for key in ["tempo", "key.root", "key.scale", "tuning.system", "tuning.concertPitch", "groove.swing"] {
            finds(.project, key)
        }
        for key in ["mixer.volume", "mixer.pan"] {
            finds(.master, key)
            finds(.track(keys), key)
        }
        finds(.track(keys), "mixer.send/" + room.description)
        for key in synthKeys + drumsKeys + samplerKeys { finds(.track(keys), key) }

        let insert = InsertID()
        XCTAssertEqual(ParameterKey(rawValue: "plugin.instrument/12").pluginParameter, PluginParameter(.instrument, address: 12))
        XCTAssertEqual(ParameterKey(rawValue: "plugin.insert/\(insert)/3").pluginParameter,
                       PluginParameter(.insert(insert), address: 3))
        XCTAssertEqual(ParameterKey(rawValue: "mixer.send/\(room)").sendTarget, room)
    }

    /// The reader's note names are the device's choice, never the song's (TH-3), and the app keeps
    /// the choice by its raw value. The first four are the earlier app's values, which it wrote to
    /// the same devices under `music.noteNaming`, so a reader who chose German there keeps H after
    /// the update. Never rename one; a new naming goes at the end.
    func testTheReadersNoteNamingKeepsTheEarlierAppsStoredValues() {
        XCTAssertEqual(NoteNaming.allCases.map(\.rawValue),
                       ["english", "german", "solfege", "sargam", "movableDo", "numbered"])
    }
}
