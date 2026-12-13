import Foundation

/// A checked proposal using the existing song command path. A layered recipe expands into
/// ordinary editable synth tracks, not a second render engine or a hidden instrument graph.
extension Genesis {
    public enum Failure: String, Error, LocalizedError, Sendable {
        case silentSlices = "This stereo loop cancels in the mono sampler. Choose MIDI drums instead."
        case changedAudio = "This audio has changed. Choose it again."
        case lockedSound = "Unlock this part’s first sound layer or keep the current sound."
        case noHits = "No usable hits here. Choose another rhythm or try slices."
        case invalid = "Genesis needs a valid musical context and 1 to 16 bars."
        case noParts = "Choose at least one part."
        case capacity = "Genesis needs enough free instrument tracks for the chosen layers."
        case meter = "Choose fewer bars: the result would cross a meter change or the song limit."
        case harmony = "This scale cannot produce the requested chords."
        case recipe = "The Genesis recipe is invalid or requires another musical context."
        public var errorDescription: String? { rawValue }
    }

    public struct GenerationRequest: Equatable, Sendable {
        public let dna: GenesisDNA
        public let context: MusicalContext
        public let meter: TimeSignature

        public init(dna: GenesisDNA, context: MusicalContext, meter: TimeSignature) {
            self.dna = dna
            self.context = context
            self.meter = meter
        }
    }

    public struct Generation: Sendable {
        public let request: GenerationRequest
        public let score: Score
    }

    public actor GenerationWorker {
        public func generate(_ request: GenerationRequest) -> Generation? {
            guard !Task.isCancelled else { return nil }
            let score = Genesis.compose(request.dna, context: request.context, meter: request.meter)
            return Task.isCancelled ? nil : Generation(request: request, score: score)
        }

        public func variants(_ request: GenerationRequest) -> [Variant]? {
            guard !Task.isCancelled else { return nil }
            let choices = Genesis.variants(of: request.dna, context: request.context, meter: request.meter)
            return Task.isCancelled ? nil : choices
        }
    }

    public static let generationWorker = GenerationWorker()

    public static func request(in project: Project, dna: GenesisDNA,
                               fallback: CreativeSketch.KeyChoice = .major) -> GenerationRequest {
        var context = project.context
        if context.scale == .chromatic { context.scale = fallback.scale }
        let meter = project.meterMap
        let start = meter.nextBarLine(atOrAfter: Arranging.placedEnd(of: project))
        return GenerationRequest(dna: dna, context: context, meter: meter.signature(at: start))
    }

    public struct Proposal {
        let edit: CreativeSongTool.Preview
        public let isolatedSong: Project
        /// The unswung destination tick, kept with the transient audition, never stored in a song.
        public let auditionStart: Tick
        public let score: Score
        public let parts: [Part]
        public let layerCount: Int
        public var detail: String { edit.detail }
        @MainActor public func apply(to store: ProjectStore) throws { try edit.apply(to: store) }
    }

    public static func preset(for part: Part) -> String {
        switch part {
        case .chords: "Soft Keys"
        case .bass: "Sub Bass"
        case .melody: "Square Lead"
        case .arpeggio: "Pluck"
        case .texture: "Warm Pad"
        }
    }

    static func level(for part: Part) -> Double {
        switch part {
        case .chords, .bass: -18
        case .melody, .arpeggio: -21
        case .texture: -24
        }
    }

    /// The layer's stored sound is entirely expressed using the existing parameter registry.
    struct Layer {
        let preset: String
        let values: [String: Double]
        let level: Double
        let pan: Double
    }

    static func layers(for part: Part, sound: GenesisSoundDNA?) throws -> [Layer] {
        let count = sound == nil ? 1 : GenesisSoundDNA.layerCount(for: part)
        return try (0..<count).map { index in
            let name: String
            if index == 0 { name = preset(for: part) }
            else {
                switch part {
                case .chords: name = "Warm Pad"
                case .melody: name = "Pluck"
                case .texture: name = "Cell Texture"
                default: throw Failure.invalid
                }
            }
            guard let base = InstrumentPreset.named(name) else { throw Failure.invalid }
            var values = base.values
            if let sound {
                guard let timbre = sound.timbre(for: part, layer: index) else { throw Failure.recipe }
                let cutoff = SynthParameter.cutoff.key.rawValue
                values[cutoff] = min(18_000, max(20, (values[cutoff] ?? 800) * (0.7 + 0.6 * timbre.brightness)))
                values[SynthParameter.character.key.rawValue] = timbre.character
                values[SynthParameter.resonance.key.rawValue] = 0.05 + 0.35 * timbre.resonance
                if name == "Cell Texture" {
                    values[SynthParameter.textureSeed.key.rawValue] = Double(timbre.textureSeed)
                }
            }
            let gain = index == 0 ? level(for: part) - (count > 1 ? 3 : 0) : level(for: part) - 9
            let pan: Double = count == 1 ? 0 : (index == 0 ? -0.15 : 0.15)
            return Layer(preset: name, values: values, level: gain, pan: pan)
        }
    }

    /// A mapping is an explicit opt-in and applies to the primary track of each part. The
    /// isolated listening project has no live sensor routes; it plays the unmodulated base.
    @MainActor public static func preview(in store: ProjectStore, dna: GenesisDNA, parts chosen: Set<Part>,
                                          fallback: CreativeSketch.KeyChoice = .major,
                                          sound: GenesisSoundDNA? = nil, mapping: MappingPreset? = nil,
                                          generation: Generation? = nil,
                                          landscape: GenesisLandscape.Scene? = nil) throws -> Proposal {
        let project = store.project
        let parts = Part.allCases.filter(chosen.contains)
        guard !parts.isEmpty else { throw Failure.noParts }
        guard (1...maximumBars).contains(dna.bars), project.context.isValid else { throw Failure.invalid }
        try landscape?.validate(in: project, parts: parts, sound: sound)
        let count = parts.reduce(landscape?.rhythm == nil ? 0 : 1) { $0 + (sound == nil ? 1 : GenesisSoundDNA.layerCount(for: $1)) }
        guard project.tracks.filter({ $0.kind == .instrument }).count <= Track.limit(for: .instrument) - count else {
            throw Failure.capacity
        }
        let input = request(in: project, dna: dna, fallback: fallback)
        let context = input.context
        let meter = project.meterMap
        let start = meter.nextBarLine(atOrAfter: Arranging.placedEnd(of: project))
        guard (0...MusicalTime.maximumTick).contains(start) else { throw Failure.meter }
        let signature = input.meter
        guard signature.isValid else { throw Failure.invalid }
        let length = Tick(dna.bars) * MusicalTime.ticksPerBar(signature)
        guard length > 0, length <= MusicalTime.maximumTick - start,
              !meter.segments.contains(where: { $0.startTick > start && $0.startTick < start + length }) else {
            throw Failure.meter
        }
        let score: Score
        if let generation, generation.request == input { score = generation.score }
        else { score = compose(dna, context: context, meter: signature) }
        guard !score.isEmpty, score.length == length, parts.allSatisfy({ !score.events($0).isEmpty }) else {
            throw Failure.harmony
        }

        let laterTempos = project.tempoChanges.filter { $0.tick > start }.map {
            TempoChange(tick: $0.tick - start, bpm: $0.bpm, curve: $0.curve)
        }
        var isolated = Project(name: "Genesis Preview", tempo: project.tempoMap.bpm(at: start),
                               tempoChanges: laterTempos, timeSignature: signature,
                               master: MixerStrip(volumeDB: -6), context: project.context)
        var taken = project.tracks.map(\.name)
        var commands: [Command] = []
        var primary: [TrackID] = []
        var details = ["\(context.title) · \(dna.density.title) · \(dna.bars) bars · starting at bar \(meter.bar(at: start) + 1)",
                       score.chords.map(\.name).joined(separator: " · ")]
        if project.context.scale == .chromatic { details.append("This result uses the displayed key; the song's key stays unchanged.") }
        for part in parts {
            for (index, base) in try layers(for: part, sound: sound).enumerated() {
                let focus = index == 0 && landscape?.part == part ? landscape : nil
                let layer = focus?.layer(from: base) ?? base
                let notes = score.events(part).map { Note(pitch: $0.pitch, velocity: $0.velocity, start: $0.start, length: $0.length) }
                let track = TrackID(), clip = ClipID(), placement = PlacementID()
                let name = Names.unique("Genesis \(part.title)" + (index == 0 ? "" : " Layer \(index + 1)"), taken: taken)
                taken.append(name)
                if index == 0 { primary.append(track) }
                let chooseSound: Command = sound == nil && focus?.preset == nil
                    ? .loadInstrumentPreset(track, name: layer.preset)
                    : .setInstrumentSound(track, preset: layer.preset, values: layer.values)
                var common: [Command] = [
                    .addTrack(id: track, name: name, kind: .instrument, index: nil),
                    chooseSound,
                    .setVolume(.track(track), db: layer.level),
                    .setPan(.track(track), pan: layer.pan),
                    .createClip(track: track, id: clip, name: "Genesis", length: length),
                    .addNotes(clip, notes),
                ]
                if let focus { common += focus.rack(on: track) }
                commands += common + [.placeClip(track: track, id: placement, clip: clip, start: start)]
                for command in common + [.placeClip(track: track, id: placement, clip: clip, start: 0)] {
                    try command.apply(to: &isolated)
                }
                details.append("\(name): \(notes.count) MIDI notes, \(layer.preset)")
            }
        }
        if let bed = try landscape?.bed(length: length, meter: signature) {
            let track = TrackID(), clip = ClipID(), placement = PlacementID()
            let name = Names.unique("Genesis Rhythm", taken: taken)
            var common: [Command] = [
                .addTrack(id: track, name: name, kind: .instrument, index: nil),
                .setInstrumentDevice(track, bed.file == nil ? .drums : .sampler),
                // Several accented kit voices can coincide. Leave room for the eight synth layers.
                .setVolume(.track(track), db: bed.file == nil ? -25 : -18)
            ]
            if let file = bed.file {
                // Already part of the song. Only the transient project needs a media declaration.
                try Command.addMedia(file).apply(to: &isolated)
                common += [.setInstrumentSample(track, file.id), .setSamplerSlices(track, bed.slices)]
            }
            common += [.createClip(track: track, id: clip, name: "Genesis Rhythm", length: length),
                       .addNotes(clip, bed.notes)]
            commands += common + [.placeClip(track: track, id: placement, clip: clip, start: start)]
            for command in common + [.placeClip(track: track, id: placement, clip: clip, start: 0)] {
                try command.apply(to: &isolated)
            }
            details.append("\(name): \(bed.notes.count) MIDI notes, \(bed.name)")
        }
        if let mapping {
            var candidate = project
            for command in commands { try command.apply(to: &candidate) }
            for track in primary {
                for spec in try mapping.plan(in: candidate, track: track) {
                    let command = Command.setModRoute(ModulationRoute(source: spec.source, target: spec.target,
                        depth: spec.depth, curve: spec.curve, polarity: spec.polarity))
                    try command.apply(to: &candidate)
                    commands.append(command)
                }
            }
            details.append("\(mapping.rawValue) on primary tracks. Listening previews the base sound; no sensor starts automatically.")
        }
        let title = parts.count == 1 ? "Genesis \(parts[0].title)" : "Genesis"
        let edit = try CreativeSongTool.Preview(commands, title: title, detail: details.joined(separator: "\n"), store: store)
        return Proposal(edit: edit, isolatedSong: isolated, auditionStart: start,
                        score: score, parts: parts, layerCount: count)
    }
}
