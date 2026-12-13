import Foundation

/// The sound of an instrument track: the preset it started from and every synth parameter
/// the musician has set. Values are stored by parameter key, so a future build that adds a
/// parameter reads an older song with that parameter at its default.
public struct InstrumentSettings: Codable, Equatable, Sendable {
    /// Which built-in instrument plays the track. Synth parameters stay stored when the
    /// device changes, so switching back restores the sound.
    public var device: InstrumentDevice {
        didSet { if device != .unrecognized { unrecognizedDevice = nil } }
    }
    /// The stored name of an instrument this build does not know (`device == .unrecognized`),
    /// written back unchanged so a later build still finds its instrument.
    public private(set) var unrecognizedDevice: String?
    /// The sample the sampler device plays; nil until one is chosen.
    public var sample: MediaID?
    /// The file the synth's wavetable engine is cut from, and into how many cycles; nil plays the
    /// factory shapes. Optional, added inside format 4 (2026-11-04).
    public var wavetable: WavetableSource?
    /// The pads the sampler's file is cut into (the break slicer); nil plays it across the keys.
    /// Optional, added inside format 4 (2026-11-04); never stored empty.
    public var slices: [SampleSlice]?
    public var preset: String
    public var values: [String: Double]
    /// The Audio Unit the plugin device plays, kept when the track switches to a built-in
    /// instrument so switching back restores it.
    public var plugin: PluginComponent?
    /// The plugin's own saved settings, as it reported them; applied when it loads.
    public var pluginState: Data?

    public init(device: InstrumentDevice = .synth, sample: MediaID? = nil, preset: String = InstrumentPreset.initial.name,
                values: [String: Double] = [:], plugin: PluginComponent? = nil, pluginState: Data? = nil,
                wavetable: WavetableSource? = nil) {
        self.device = device
        self.sample = sample
        self.wavetable = wavetable
        self.preset = preset
        self.values = values
        self.plugin = plugin
        self.pluginState = pluginState
    }

    private enum CodingKeys: String, CodingKey { case device, sample, wavetable, preset, values, plugin, pluginState, slices }

    /// Songs written before devices existed are synth tracks. A device from a later build opens
    /// as `.unrecognized`: the track plays nothing here and keeps its instrument for that build,
    /// instead of the whole song being refused.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let name = try c.decodeIfPresent(String.self, forKey: .device) ?? InstrumentDevice.synth.rawValue
        if let known = InstrumentDevice(rawValue: name), known != .unrecognized {
            device = known
        } else {
            device = .unrecognized
            unrecognizedDevice = name
        }
        sample = try c.decodeIfPresent(MediaID.self, forKey: .sample)
        wavetable = try c.decodeIfPresent(WavetableSource.self, forKey: .wavetable)
        preset = try c.decode(String.self, forKey: .preset)
        values = try c.decode([String: Double].self, forKey: .values)
        plugin = try c.decodeIfPresent(PluginComponent.self, forKey: .plugin)
        pluginState = try c.decodeIfPresent(Data.self, forKey: .pluginState)
        slices = try c.decodeIfPresent([SampleSlice].self, forKey: .slices)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(unrecognizedDevice ?? device.rawValue, forKey: .device)
        try c.encodeIfPresent(sample, forKey: .sample)
        try c.encodeIfPresent(wavetable, forKey: .wavetable)
        try c.encode(preset, forKey: .preset)
        try c.encode(values, forKey: .values)
        try c.encodeIfPresent(plugin, forKey: .plugin)
        try c.encodeIfPresent(pluginState, forKey: .pluginState)
        if let slices, !slices.isEmpty { try c.encode(slices, forKey: .slices) }
    }

    /// The wavetable's file while the synth plays its wavetable engine: what is heard. Nil otherwise.
    public var heardWavetable: MediaID? {
        guard device == .synth, let wavetable,
              Int(value(.engine).rounded()) == WavetableSource.engineIndex else { return nil }
        return wavetable.media
    }

    /// The value the track plays: the stored one, or the row's song default.
    public func value(_ parameter: SynthParameter) -> Double {
        values[parameter.key.rawValue] ?? parameter.songDefault
    }

    /// Whether the synth sounds other than its preset: a value moved since the preset loaded.
    /// Compared as the synth plays them, so a value turned back to the preset's own reads as the
    /// preset again, and a synth value only a later build knows changes nothing here. False for
    /// a preset this build does not know: there is nothing to compare with.
    public var isEditedFromPreset: Bool {
        guard let loaded = InstrumentPreset.named(preset) else { return false }
        let preset = InstrumentSettings(values: loaded.values)
        return SynthParameter.all.contains { value($0) != preset.value($0) }
    }
}

/// Where the synth's wavetable engine takes its cycles from: an audio file of the song, cut into
/// `frames` single cycles spread across it. The frame count is stored, so a song's Position finds
/// the same cycle in every build. The cutting itself (pitch, zero crossings, band limits) is the
/// engine's, deterministic, and never stored.
public struct WavetableSource: Codable, Equatable, Hashable, Sendable {
    public var media: MediaID
    public var frames: Int

    /// The most cycles a table holds (`WavetableBank.maximumFrames` in EchoelDSP).
    public static let frameRange: ClosedRange<Int> = 2...64

    public init(media: MediaID, frames: Int) {
        self.media = media
        self.frames = frames
    }

    /// The cycles a file is cut into when it is chosen: one per 2048 frames of the file, at least 2
    /// and at most 64 — a short sound gives a short table, a long one sweeps through its whole length.
    public static func frames(for file: MediaFile) -> Int {
        Swift.min(Swift.max(file.frameCount / 2_048, frameRange.lowerBound), frameRange.upperBound)
    }

    /// The `synth.engine` index of the wavetable engine: the media is heard only while it plays.
    public static let engineIndex = 9
}

/// The built-in instruments. Stored by name in the song; never rename a case.
public enum InstrumentDevice: String, Codable, CaseIterable, Sendable {
    /// The polyphonic subtractive synth.
    case synth
    /// The drum kit on the General MIDI drum map, played by the step sequencer.
    case drums
    /// Plays one imported audio file across the keyboard.
    case sampler
    /// A third-party Audio Unit instrument (`InstrumentSettings.plugin`).
    case plugin
    /// An instrument from a later build, kept by name (`InstrumentSettings.unrecognizedDevice`)
    /// and silent here. Never chosen, only read from a file.
    case unrecognized

    public var title: String {
        switch self {
        case .synth: "Synth"
        case .drums: "Drums"
        case .sampler: "Sampler"
        case .plugin: "Plugin"
        case .unrecognized: "Unknown"
        }
    }

    /// The instruments the app plays itself; `plugin` is chosen through `instrument.plugin`.
    public static let builtIn: [InstrumentDevice] = [.synth, .drums, .sampler]
    /// What a track can be set to.
    public static let choosable: [InstrumentDevice] = builtIn + [.plugin]
}

/// The built-in synth's parameters: names, ranges, defaults and how a control maps onto
/// them. The engine turns these values into a DSP patch; nothing else interprets them.
public struct SynthParameter: Sendable, Equatable {
    public let key: ParameterKey
    public let title: String
    public let unit: ParameterUnit
    public let range: ClosedRange<Double>
    /// Where the instrument's plugin starts (the Audio Unit publishes it).
    public let defaultValue: Double
    /// What a song's track plays while it stores no value, and what a double tap returns to. The
    /// plugin's default everywhere but the drums' level: the app always played the kit at unity
    /// while the plugin starts at 0.8, and a song that stores no level must sound as it did.
    public let songDefault: Double
    public let taper: ParameterTaper
    public let choices: [String]

    /// The synth's parameters as a closed list, in display order. Every row of `all` is one case,
    /// so a new synth parameter is a new case — and the engine's mapping to sound (`PatchField`
    /// in EchoelKernels, an exhaustive `switch` over these cases) does not compile until it is
    /// mapped. The case names are part of the code, not of the file: songs store the keys.
    public enum Name: Sendable, CaseIterable {
        // A new row goes at the end: a song stores the key, and the plugin its place.
        case waveform, cutoff, resonance, filterAmount, filterDecay, attack, decay, sustain, release, level, engine, character, filter
        case vibrato
        // Appended 2026-11-04 (EchoelTools A2): the bass-line glide and accent.
        case slide, accent
        // Appended 2026-11-04 (EchoelTools A10): the texture engine's automaton.
        case textureRule, textureDensity, textureRate, textureSeed
        // Appended 2026-11-06: the DDSP engine's spectral profile.
        case ddspProfile
        case onsetSoftness
        case morphX, morphY, acousticDetail

        /// The row this case stands for. Builds a value: read it off the render thread.
        public var parameter: SynthParameter {
            switch self {
            case .waveform: SynthParameter("synth.waveform", "Waveform", .choice, 0...3, 1, .stepped,
                                           choices: ["Sine", "Saw", "Square", "Triangle"])
            case .cutoff: SynthParameter("synth.cutoff", "Cutoff", .hertz, 20...18_000, 800, .exponential)
            case .resonance: SynthParameter("synth.resonance", "Resonance", .amount, 0...0.95, 0.3, .linear)
            case .filterAmount: SynthParameter("synth.filterAmount", "Filter Envelope", .octaves, 0...8, 3, .linear)
            case .filterDecay: SynthParameter("synth.filterDecay", "Filter Decay", .seconds, 0.001...10, 0.3, .exponential)
            case .attack: SynthParameter("synth.attack", "Attack", .seconds, 0.001...10, 0.003, .exponential)
            case .decay: SynthParameter("synth.decay", "Decay", .seconds, 0.001...10, 0.2, .exponential)
            case .sustain: SynthParameter("synth.sustain", "Sustain", .amount, 0...1, 0.7, .linear)
            case .release: SynthParameter("synth.release", "Release", .seconds, 0.001...10, 0.25, .exponential)
            case .level: SynthParameter("synth.level", "Level", .amount, 0...1, 0.25, .linear)
            // The engine stores the index of its choice: a new engine goes at the end.
            case .engine: SynthParameter("synth.engine", "Engine", .choice, 0...11, 0, .stepped,
                                         choices: ["Classic", "Supersaw", "FM", "Sub", "Morph", "Mallet", "DDSP", "Choir",
                                                   "Pluck", "Wavetable", "Texture", "Acoustic Morph XY"])
            case .character: SynthParameter("synth.character", "Character", .amount, 0...1, 0.5, .linear)
            case .filter: SynthParameter("synth.filter", "Filter", .choice, 0...1, 0, .stepped, choices: ["Clean", "Ladder"])
            // The vibrato with the modulation wheel at rest (W12): what a route moves with the pulse.
            case .vibrato: SynthParameter("synth.vibrato", "Vibrato", .amount, 0...1, 0, .linear)
            // A key struck while another is held glides there on the same voice (0: off).
            case .slide: SynthParameter("synth.slide", "Slide", .seconds, 0...2, 0, .linear)
            // A note at velocity 100 or more opens the filter further and plays louder (0: off).
            case .accent: SynthParameter("synth.accent", "Accent", .amount, 0...1, 0, .linear)
            // The texture engine (A10). The rule stores the index of its choice, Wolfram's number
            // as its name: a new rule goes at the end.
            case .textureRule: SynthParameter("synth.textureRule", "Rule", .choice, 0...7, 0, .stepped,
                                              choices: ["90", "30", "110", "150", "184", "45", "73", "105"])
            // How many of the sixteen partials may sound: 0 the fundamental alone, 1 all.
            case .textureDensity: SynthParameter("synth.textureDensity", "Density", .amount, 0...1, 0.6, .linear)
            // Generations a second; 0 holds the row.
            case .textureRate: SynthParameter("synth.textureRate", "Evolve Rate", .hertz, 0...40, 8, .linear)
            // The row each note starts from: 0 a single middle cell, any other a row drawn from it.
            case .textureSeed: SynthParameter("synth.textureSeed", "Seed", .amount, 0...9_999, 0, .stepped)
            case .morphX: SynthParameter("synth.morphX", "Morph X", .amount, 0...1, 0.5, .linear)
            case .morphY: SynthParameter("synth.morphY", "Morph Y", .amount, 0...1, 0.5, .linear)
            case .acousticDetail: SynthParameter("synth.acousticDetail", "Resonant Detail", .amount, 0...1, 0, .linear)
            case .onsetSoftness: SynthParameter("synth.onsetSoftness", "Onset Softness", .amount, 0...1, 0, .linear)
            // The DDSP engine's spectrum. Index 0 is the one it always had, set by Character; the
            // others are fixed shapes, Character still setting the tone/breath blend. Stored by
            // index: a new profile goes at the end (the names are the display's, not the file's).
            case .ddspProfile: SynthParameter("synth.ddspProfile", "Profile", .choice, 0...9, 0, .stepped,
                                              choices: ["Character", "Metallic", "Hollow", "Bell", "Flat",
                                                        "Bowed", "Brass", "Low Bowed", "Reed", "Double Reed"])
            }
        }

        /// The case whose row is stored under `key`; nil for a key the synth does not have.
        public init?(_ key: ParameterKey) {
            guard let name = Self.allCases.first(where: { $0.parameter.key == key }) else { return nil }
            self = name
        }
    }

    public static let waveform = Name.waveform.parameter
    public static let cutoff = Name.cutoff.parameter
    public static let resonance = Name.resonance.parameter
    public static let filterAmount = Name.filterAmount.parameter
    public static let filterDecay = Name.filterDecay.parameter
    public static let attack = Name.attack.parameter
    public static let decay = Name.decay.parameter
    public static let sustain = Name.sustain.parameter
    public static let release = Name.release.parameter
    public static let level = Name.level.parameter
    public static let engine = Name.engine.parameter
    public static let character = Name.character.parameter
    public static let filter = Name.filter.parameter
    public static let vibrato = Name.vibrato.parameter
    public static let slide = Name.slide.parameter
    public static let accent = Name.accent.parameter
    public static let textureRule = Name.textureRule.parameter
    public static let textureDensity = Name.textureDensity.parameter
    public static let textureRate = Name.textureRate.parameter
    public static let textureSeed = Name.textureSeed.parameter
    public static let acousticEngineIndex = 11
    public static let morphX = Name.morphX.parameter
    public static let morphY = Name.morphY.parameter
    public static let acousticDetail = Name.acousticDetail.parameter
    public static let onsetSoftness = Name.onsetSoftness.parameter
    public static let ddspProfile = Name.ddspProfile.parameter
    /// The rows only the texture engine plays: the Sound page shows them while it is chosen.
    public static let textureRows: [SynthParameter] = [textureRule, textureDensity, textureRate, textureSeed]
    /// The `synth.engine` index of the texture engine.
    public static let textureEngineIndex = 10
    /// The `synth.engine` index of the DDSP engine, the only one that hears `ddspProfile`.
    public static let ddspEngineIndex = 6

    /// In display order: one row per `Name`.
    public static let all: [SynthParameter] = Name.allCases.map(\.parameter)

    /// The synth's row for `key`; nil for a drums or sampler key. A lane plays, and
    /// `Project.parameters` lists, the rows of the device a track plays
    /// (`InstrumentDevice.parameters`); what a command may write and a song stores is `builtIn`.
    public static func named(_ key: ParameterKey) -> SynthParameter? {
        all.first { $0.key == key }
    }

    /// A built-in instrument's row for `key` — the synth's, the drums' or the sampler's: the
    /// values an instrument's `values` stores and `instrument.parameter` writes.
    public static func builtIn(_ key: ParameterKey) -> InstrumentParameter? {
        named(key) ?? InstrumentDevice.builtIn.flatMap(\.parameters).first { $0.key == key }
    }

    // The drums' and the sampler's rows, in the order their plugins publish them. Read through
    // `InstrumentDevice.parameters`. A song stores their values and lanes under these keys, so
    // the names, the order and the sampler mode's choices are frozen (Law 3, `StoredNamesTests`).
    public static let drumsLevel = SynthParameter("drums.level", "Level", .amount, 0...1, 0.8, .linear, songDefault: 1)
    // The kit's sound beyond its level (EchoelTools A11, 2026-11-04), appended after it: how far
    // the kick's pitch falls, the hats' and the toms' models, then each piece's tune, decay and
    // level. Every default plays the kit exactly as it sounded before these rows existed.
    public static let drumsKickGlide = SynthParameter("drums.kickGlide", "Kick Glide", .amount, 0...4, 1, .linear)
    public static let drumsHatModel = SynthParameter("drums.hatModel", "Hats", .choice, 0...1, 0, .stepped,
                                                     choices: ["Noise", "Metal"])
    public static let drumsTomModel = SynthParameter("drums.tomModel", "Toms", .choice, 0...1, 0, .stepped,
                                                     choices: ["Sine", "Modal"])
    /// The kit's pieces as their rows name them, in the kit's order (kick … crash).
    public static let drumPieces: [(key: String, title: String)] = [
        ("kick", "Kick"), ("snare", "Snare"), ("clap", "Clap"), ("lowTom", "Low Tom"), ("highTom", "High Tom"),
        ("closedHat", "Closed Hat"), ("openHat", "Open Hat"), ("crash", "Crash"),
    ]
    /// Per piece: tune in semitones, decay as a factor on the piece's own length, level as a factor.
    public static let drumsPieceRows: [SynthParameter] = drumPieces.flatMap(drumsRows)

    /// A piece's three rows under its key: `drums.<key>.tune`, `.decay` and `.level`.
    static func drumsRows(_ piece: (key: String, title: String)) -> [SynthParameter] {
        [SynthParameter("drums.\(piece.key).tune", "\(piece.title) Tune", .amount, -24...24, 0, .linear),
         SynthParameter("drums.\(piece.key).decay", "\(piece.title) Decay", .amount, 0.1...4, 1, .exponential),
         SynthParameter("drums.\(piece.key).level", "\(piece.title) Level", .amount, 0...1, 1, .linear)]
    }
    /// The kick's model, appended after the pieces' rows (2026-12-04): index 0 is the kick as it
    /// always sounded. A song stores the index, so a further model goes at the end.
    public static let drumsKickModel = SynthParameter("drums.kickModel", "Kick", .choice, 0...1, 0, .stepped,
                                                      choices: ["Sine", "Punch"])
    /// The snare's model, after the kick's: index 0 is the snare as it always sounded.
    public static let drumsSnareModel = SynthParameter("drums.snareModel", "Snare", .choice, 0...1, 0, .stepped,
                                                       choices: ["Noise", "Shell"])
    /// The clap's model, after the snare's: index 0 is the clap as it always sounded.
    public static let drumsClapModel = SynthParameter("drums.clapModel", "Clap", .choice, 0...1, 0, .stepped,
                                                      choices: ["Noise", "Hands"])
    /// What note 37, the General MIDI side stick, plays, after the clap's model: index 0 the clap
    /// as it always did, so a song that has always heard a clap there still does; index 1 the rim.
    public static let drumsSideStick = SynthParameter("drums.sideStick", "Note 37", .choice, 0...1, 0, .stepped,
                                                      choices: ["Clap", "Rim"])
    /// The rim's tune, decay and level, after the side stick's row and under the keys the other
    /// pieces' rows have (`drums.<piece>.tune`); not in `drumPieces`, whose rows sit before the
    /// models and whose order is the plugin's addresses.
    public static let drumsRimTune = SynthParameter("drums.rim.tune", "Rim Tune", .amount, -24...24, 0, .linear)
    public static let drumsRimDecay = SynthParameter("drums.rim.decay", "Rim Decay", .amount, 0.1...4, 1, .exponential)
    public static let drumsRimLevel = SynthParameter("drums.rim.level", "Rim Level", .amount, 0...1, 1, .linear)
    /// The pieces added after the rim (2026-12-04), the cowbell on note 56 and the clave on note
    /// 75, in their order. Their rows come after the rim's under the keys every piece's rows have;
    /// a host finds a row by its place, so a further piece's rows go at the end.
    public static let drumsLaterPieces: [(key: String, title: String)] = [("cowbell", "Cowbell"), ("clave", "Clave")]
    public static let drumsLaterPieceRows: [SynthParameter] = drumsLaterPieces.flatMap(drumsRows)
    /// What notes 47 and 48, the General MIDI low-mid and high-mid toms, play: index 0 the high tom
    /// as they always did, index 1 the mid tom.
    public static let drumsMidTomNotes = SynthParameter("drums.midTomNotes", "Notes 47, 48", .choice, 0...1, 0, .stepped,
                                                        choices: ["High Tom", "Mid Tom"])
    /// What notes 51 and 59, the General MIDI ride cymbals, and 53, the ride bell, play: index 0
    /// the crash on 51 and 59 and nothing on 53 as always, index 1 the ride on all three.
    public static let drumsRideNotes = SynthParameter("drums.rideNotes", "Notes 51, 53, 59", .choice, 0...1, 0, .stepped,
                                                      choices: ["Crash", "Ride"])
    /// The pieces behind those choices (2026-12-04), the mid tom and the ride, in their order.
    public static let drumsChosenPieces: [(key: String, title: String)] = [("midTom", "Mid Tom"), ("ride", "Ride")]
    /// After the clave's rows: the two choices, then the mid tom's three rows and the ride's. A host
    /// finds a row by its place, so whatever comes next goes after these.
    public static let drumsChosenPieceRows: [SynthParameter] = [drumsMidTomNotes, drumsRideNotes]
        + drumsChosenPieces.flatMap(drumsRows)
    /// Whether notes 56 and 75, the General MIDI cowbell and claves, sound: index 0 nothing, as they
    /// never did before the cowbell and the clave existed, so an old song or MIDI file stays as it
    /// sounded; index 1 the cowbell and the clave. After every other drum row.
    public static let drumsPercussionNotes = SynthParameter("drums.percussionNotes", "Notes 56, 75", .choice, 0...1, 0, .stepped,
                                                            choices: ["Silent", "Cowbell, Clave"])
    public static let samplerRoot = SynthParameter("sampler.root", "Root key", .amount, 0...127, 60, .stepped)
    public static let samplerAttack = SynthParameter("sampler.attack", "Attack", .seconds, 0.001...2, 0.001, .exponential)
    public static let samplerRelease = SynthParameter("sampler.release", "Release", .seconds, 0.01...5, 0.15, .exponential)
    public static let samplerLevel = SynthParameter("sampler.level", "Level", .amount, 0...1, 0.8, .linear)
    public static let samplerMode = SynthParameter("sampler.mode", "Mode", .choice, 0...1, 0, .stepped,
                                                   choices: ["Gate", "One-shot"])

    init(_ key: String, _ title: String, _ unit: ParameterUnit, _ range: ClosedRange<Double>, _ defaultValue: Double,
         _ taper: ParameterTaper, choices: [String] = [], songDefault: Double? = nil) {
        self.key = ParameterKey(rawValue: key)
        self.title = title
        self.unit = unit
        self.range = range
        self.defaultValue = defaultValue
        self.songDefault = songDefault ?? defaultValue
        self.taper = taper
        self.choices = choices
    }

    /// A row of a device the track does not play names that device and says so: its lane waits
    /// in the song, silent, and must not read like the playing device's row of the same title.
    func descriptor(track: Track) -> ParameterDescriptor {
        var name = "\(track.name) \(title)"
        if !track.instrument.device.parameters.contains(where: { $0.key == key }),
           let owner = InstrumentDevice.builtIn.first(where: { $0.parameters.contains { $0.key == key } }) {
            name = "\(track.name) \(owner.title) \(title) (not playing)"
        }
        return ParameterDescriptor(address: ParameterAddress(.track(track.id), key), title: name,
                                   unit: unit, range: range, defaultValue: songDefault, taper: taper, choices: choices)
    }

    /// Whether `value` is one this parameter accepts.
    func accepts(_ value: Double) -> Bool {
        guard value.isFinite, range.contains(value) else { return false }
        return taper != .stepped || value == value.rounded()
    }
}

/// One row of a built-in instrument's parameter table. The type began as the synth's and keeps
/// its name in the code that predates the other tables; new code says what it means.
public typealias InstrumentParameter = SynthParameter

extension InstrumentDevice {
    /// The device's parameter table in the order its plugin publishes it (the Audio Unit address is
    /// the index). Empty for a third-party plugin and an instrument from a later build. Builds an
    /// array: never read it on the render thread.
    public var parameters: [InstrumentParameter] {
        switch self {
        case .synth: SynthParameter.all
        case .drums: [.drumsLevel, .drumsKickGlide, .drumsHatModel, .drumsTomModel] + SynthParameter.drumsPieceRows
            + [.drumsKickModel, .drumsSnareModel, .drumsClapModel, .drumsSideStick, .drumsRimTune, .drumsRimDecay, .drumsRimLevel]
            + SynthParameter.drumsLaterPieceRows + SynthParameter.drumsChosenPieceRows + [.drumsPercussionNotes]
        case .sampler: [.samplerRoot, .samplerAttack, .samplerRelease, .samplerLevel, .samplerMode]
        case .plugin, .unrecognized: []
        }
    }
}

/// A starting sound. Loading one replaces every synth value of the track and keeps its other values.
public struct InstrumentPreset: Sendable, Equatable {
    public let name: String
    public let values: [String: Double]

    public enum Family: String, Sendable, CaseIterable {
        case general = "General"
        case bass = "Bass"
        case keys = "Keys & Leads"
        case pads = "Pads & Textures"
        case voice = "Voices"
        case acoustic = "Acoustic Morph XY"
    }

    /// Presentation only. Songs store the sound's name and hosts store its index in the flat list.
    public let family: Family

    init(_ name: String, family: Family = .general, _ values: [SynthParameter: Double] = [:]) {
        self.family = family
        self.name = name
        self.values = Dictionary(uniqueKeysWithValues: values.map { ($0.key.key.rawValue, $0.value) })
    }

    private static func acoustic(_ name: String, x: Double, y: Double, cutoff: Double,
                                 character: Double, release: Double, detail: Double = 0) -> InstrumentPreset {
        var values: [SynthParameter: Double] = [
            .engine: Double(SynthParameter.acousticEngineIndex), .morphX: x, .morphY: y, .character: character,
            .cutoff: cutoff, .resonance: 0.08, .filterAmount: 0, .attack: 0.001, .decay: 0.5,
            .sustain: 1, .release: release, .level: 0.22
        ]
        if detail > 0 { values[.acousticDetail] = detail }
        return InstrumentPreset(name, family: .acoustic, values)
    }

    public static let initial = InstrumentPreset("Init")

    public static let all: [InstrumentPreset] = [
        initial,
        InstrumentPreset("Pluck", family: .keys, [.waveform: 1, .cutoff: 400, .resonance: 0.35, .filterAmount: 4.5, .filterDecay: 0.2,
                                   .attack: 0.002, .decay: 0.25, .sustain: 0, .release: 0.2, .level: 0.3]),
        InstrumentPreset("Warm Pad", family: .pads, [.waveform: 1, .cutoff: 600, .resonance: 0.2, .filterAmount: 1.5, .filterDecay: 1.5,
                                      .attack: 0.6, .decay: 1, .sustain: 0.8, .release: 1.2, .level: 0.2]),
        InstrumentPreset("Sub Bass", family: .bass, [.waveform: 0, .cutoff: 300, .resonance: 0.1, .filterAmount: 0.5, .filterDecay: 0.3,
                                      .attack: 0.003, .decay: 0.3, .sustain: 0.9, .release: 0.12, .level: 0.35]),
        InstrumentPreset("Square Lead", family: .keys, [.waveform: 2, .cutoff: 1_800, .resonance: 0.4, .filterAmount: 2, .filterDecay: 0.4,
                                         .attack: 0.005, .decay: 0.3, .sustain: 0.7, .release: 0.25, .level: 0.22]),
        InstrumentPreset("Soft Keys", family: .keys, [.waveform: 3, .cutoff: 2_500, .resonance: 0.2, .filterAmount: 1, .filterDecay: 0.6,
                                       .attack: 0.004, .decay: 0.8, .sustain: 0.3, .release: 0.5, .level: 0.3]),
        // The choir's (VOX): each names its engine and its vowel (character: 0 oo, 0.25 oh, 0.5 ah),
        // so it sounds as its name says on any page. Slow to swell and to fade, as a choir breathes;
        // the filter stays open above the formants, which shape the sound.
        InstrumentPreset("Choir Ah", family: .voice, [.engine: 7, .character: 0.5, .cutoff: 6_000, .resonance: 0.1, .filterAmount: 0,
                                      .filterDecay: 0.3, .attack: 0.25, .decay: 0.6, .sustain: 0.9, .release: 0.8,
                                      .level: 0.35]),
        InstrumentPreset("Choir Oo", family: .voice, [.engine: 7, .character: 0, .cutoff: 4_000, .resonance: 0.1, .filterAmount: 0,
                                      .filterDecay: 0.3, .attack: 0.35, .decay: 0.6, .sustain: 0.9, .release: 1,
                                      .level: 0.38]),
        InstrumentPreset("Low Chant", family: .voice, [.engine: 7, .character: 0.25, .cutoff: 2_200, .resonance: 0.1, .filterAmount: 0,
                                       .filterDecay: 0.3, .attack: 0.5, .decay: 0.8, .sustain: 0.95, .release: 1.4,
                                       .level: 0.4]),
        // The bass pair of EchoelTools A3. Reese: two saws beating against each other — the
        // supersaw held close — under the ladder, slowly opening. 808 Glide: a sine that falls away,
        // each overlapping note gliding into the next, accented notes punching through.
        InstrumentPreset("Reese Bass", family: .bass, [.engine: 1, .character: 0.18, .filter: 1, .cutoff: 420, .resonance: 0.25,
                                        .filterAmount: 1.2, .filterDecay: 0.6, .attack: 0.005, .decay: 0.4, .sustain: 0.9,
                                        .release: 0.2, .level: 0.3]),
        InstrumentPreset("808 Glide", family: .bass, [.engine: 3, .character: 0.15, .waveform: 0, .cutoff: 1_200, .resonance: 0.1,
                                       .filterAmount: 0.8, .filterDecay: 0.25, .attack: 0.002, .decay: 1.6, .sustain: 0.25,
                                       .release: 0.35, .level: 0.38, .slide: 0.12, .accent: 0.4]),
        // The texture engine's (A10): rule 90 growing from the middle cell, the harmonics opening
        // and closing a few times a second under a slow swell, the filter open above them.
        InstrumentPreset("Cell Texture", family: .pads, [.engine: 10, .character: 0.55, .textureRule: 0, .textureDensity: 0.8,
                                          .textureRate: 6, .textureSeed: 0, .cutoff: 9_000, .resonance: 0.1,
                                          .filterAmount: 0, .filterDecay: 0.3, .attack: 0.3, .decay: 0.6, .sustain: 0.9,
                                          .release: 1.2, .level: 0.35]),
        // Short enough to leave space for a kick between sixteenth notes at 150 BPM.
        InstrumentPreset("Pocket Pulse", family: .bass, [.engine: 0, .waveform: 1, .filter: 1, .cutoff: 360, .resonance: 0.2,
                                          .filterAmount: 3.2, .filterDecay: 0.045, .attack: 0.001, .decay: 0.075,
                                          .sustain: 0.08, .release: 0.018, .level: 0.34, .accent: 0.3,
                                          .onsetSoftness: 0.7]),
        acoustic("Nylon String", x: 0, y: 0, cutoff: 7_200, character: 0.42, release: 0.32),
        acoustic("Steel String", x: 0, y: 1, cutoff: 14_000, character: 0.78, release: 0.52),
        acoustic("Marimba", x: 1, y: 0, cutoff: 9_600, character: 0.48, release: 0.48),
        acoustic("Glockenspiel", x: 1, y: 1, cutoff: 16_000, character: 0.62, release: 1.4),
        acoustic("Chamber Harp", x: 0.025, y: 0.19, cutoff: 8_100, character: 0.38, release: 1.15, detail: 1),
        acoustic("Bronze Strings", x: 0.04, y: 0.92, cutoff: 13_500, character: 0.76, release: 1.05, detail: 1),
        acoustic("Hollow Wood", x: 0.94, y: 0.035, cutoff: 6_400, character: 0.55, release: 0.68, detail: 0.82),
        acoustic("Glass Bells", x: 0.96, y: 0.97, cutoff: 11_800, character: 0.51, release: 1.95, detail: 1),
    ]

    public static func named(_ name: String) -> InstrumentPreset? {
        all.first { $0.name == name }
    }

    /// The drum plugin's starting kits, the ones a host lists in its preset menu
    /// (`InstrumentKernelPreset.factory(for: .drums)`); the app's own Drums track does not list
    /// them yet. A host stores a kit by its place, so the order only grows at the end and a name
    /// never changes. Every kit names the kit level the plugin starts at, so "Init" is the sound
    /// a newly loaded plugin makes; a row a kit does not name is at its song default.
    public static let drumKits: [InstrumentPreset] = [
        InstrumentPreset(kit: "Init", [:]),
        InstrumentPreset(kit: "Tight", [
            "drums.kickGlide": 0.6, "drums.kick.decay": 0.7, "drums.snare.decay": 0.6, "drums.clap.decay": 0.6,
            "drums.lowTom.decay": 0.7, "drums.highTom.decay": 0.7, "drums.closedHat.decay": 0.5,
            "drums.openHat.decay": 0.5, "drums.crash.decay": 0.5,
        ]),
        InstrumentPreset(kit: "Deep", [
            "drums.kickGlide": 2, "drums.kick.tune": -3, "drums.kick.decay": 1.6, "drums.snare.tune": -2,
            "drums.snare.decay": 1.2, "drums.lowTom.tune": -3, "drums.lowTom.decay": 1.3,
            "drums.highTom.tune": -3, "drums.highTom.decay": 1.3,
        ]),
        InstrumentPreset(kit: "Bright", [
            "drums.hatModel": 1, "drums.tomModel": 1, "drums.snare.tune": 2, "drums.clap.tune": 2,
            "drums.closedHat.tune": 2, "drums.openHat.tune": 2, "drums.crash.tune": 2,
        ]),
        InstrumentPreset(kit: "Long Kick", [
            "drums.kickGlide": 3, "drums.kick.tune": -5, "drums.kick.decay": 3, "drums.snare.level": 0.9,
        ]),
        InstrumentPreset(kit: "Soft", [
            "drums.kick.level": 0.8, "drums.snare.level": 0.7, "drums.snare.decay": 1.2, "drums.clap.level": 0.6,
            "drums.closedHat.level": 0.6, "drums.openHat.level": 0.5, "drums.crash.level": 0.4,
        ]),
    ]

    /// The sampler plugin's starting envelopes, the ones a host lists in its preset menu
    /// (`InstrumentKernelPreset.factory(for: .sampler)`); the app's Sampler track does not list
    /// them yet. Choosing one leaves the root key, which belongs to the sample. Same order rule as
    /// the kits: a host stores one by its place.
    public static let samplerShapes: [InstrumentPreset] = [
        InstrumentPreset("Init"),
        InstrumentPreset("Tight", [.samplerAttack: 0.001, .samplerRelease: 0.05]),
        InstrumentPreset("Soft Start", [.samplerAttack: 0.08, .samplerRelease: 0.4]),
        InstrumentPreset("Swell", [.samplerAttack: 0.8, .samplerRelease: 1.5]),
        InstrumentPreset("Long Tail", [.samplerAttack: 0.005, .samplerRelease: 3]),
        InstrumentPreset("One-Shot", [.samplerMode: 1, .samplerRelease: 0.3]),
    ]

    /// A drum kit by its rows' stored keys (the piece rows are built from `drumPieces`, so they
    /// have no static names), with the plugin's starting kit level unless the kit names another.
    init(kit name: String, _ values: [String: Double]) {
        self.name = name
        family = .general
        var stored = values
        if stored[SynthParameter.drumsLevel.key.rawValue] == nil {
            stored[SynthParameter.drumsLevel.key.rawValue] = SynthParameter.drumsLevel.defaultValue
        }
        self.values = stored
    }
}

extension SynthParameter: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(key) }
}
