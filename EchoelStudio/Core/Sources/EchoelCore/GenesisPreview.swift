import Foundation

/// A Genesis result as a checked proposal: one new built-in track per chosen part, each with a
/// fitting sound and one clip of the part's notes, placed on the first bar line after the song's
/// arrangement. Nothing changes until `apply`, which is one undo step; the isolated song lets the
/// app play the result before that (`SketchAudition`). The song's key, tempo and sounds stay the
/// musician's; a song without a key uses the key the page shows, for this result only.
extension Genesis {
    public enum Failure: String, Error, LocalizedError, Sendable {
        case invalid = "Genesis needs a valid musical context and 1 to 16 bars."
        case noParts = "Choose at least one part."
        case capacity = "Genesis needs one free instrument track for each part you add."
        case meter = "Choose fewer bars: the result would cross a meter change or the song limit."
        case harmony = "This scale cannot produce the requested chords."
        public var errorDescription: String? { rawValue }
    }

    /// The checked edit, the isolated song for listening, and the notes it writes.
    public struct Proposal {
        let edit: CreativeSongTool.Preview
        public let isolatedSong: Project
        public let score: Score
        /// The parts it adds, in the order of `Part.allCases`.
        public let parts: [Part]
        public var detail: String { edit.detail }
        @MainActor public func apply(to store: ProjectStore) throws { try edit.apply(to: store) }
    }

    /// The built-in sound each part starts with; the musician changes it like any other.
    public static func preset(for part: Part) -> String {
        switch part {
        case .chords: "Soft Keys"
        case .bass: "Sub Bass"
        case .melody: "Square Lead"
        case .arpeggio: "Pluck"
        case .texture: "Warm Pad"
        }
    }

    /// A starting level under the mix, so a result sits in a song rather than over it.
    static func level(for part: Part) -> Double {
        switch part {
        case .chords, .bass: -18
        case .melody, .arpeggio: -21
        case .texture: -24
        }
    }

    /// Shared inputs for the displayed score, variations and the actual proposal.
    public struct Frame: Equatable, Sendable {
        public let context: MusicalContext
        public let meter: TimeSignature
        public let start: Tick
    }

    public static func frame(in project: Project, fallback: CreativeSketch.KeyChoice = .major) -> Frame {
        var context = project.context
        if context.scale == .chromatic { context.scale = fallback.scale }
        let map = project.meterMap
        let start = map.nextBarLine(atOrAfter: Arranging.placedEnd(of: project))
        return Frame(context: context, meter: map.signature(at: start), start: start)
    }

    @MainActor public static func preview(in store: ProjectStore, dna: GenesisDNA, parts chosen: Set<Part>,
                                          fallback: CreativeSketch.KeyChoice = .major,
                                          sound: GenesisSoundDNA? = nil) throws -> Proposal {
        let project = store.project
        let parts = Part.allCases.filter(chosen.contains)
        guard !parts.isEmpty else { throw Failure.noParts }
        guard (1...maximumBars).contains(dna.bars), project.context.isValid else { throw Failure.invalid }
        guard project.tracks.filter({ $0.kind == .instrument }).count <= Track.limit(for: .instrument) - parts.count else {
            throw Failure.capacity
        }
        let inputs = frame(in: project, fallback: fallback)
        let context = inputs.context
        let meter = project.meterMap
        let start = inputs.start
        guard (0...MusicalTime.maximumTick).contains(start) else { throw Failure.meter }
        let signature = inputs.meter
        guard signature.isValid else { throw Failure.invalid }
        let length = Tick(dna.bars) * MusicalTime.ticksPerBar(signature)
        guard length > 0, length <= MusicalTime.maximumTick - start,
              !meter.segments.contains(where: { $0.startTick > start && $0.startTick < start + length }) else {
            throw Failure.meter
        }
        let score = compose(dna, context: context, meter: signature)
        guard !score.isEmpty, score.length == length else { throw Failure.harmony }

        let laterTempos = project.tempoChanges.filter { $0.tick > start }.map {
            TempoChange(tick: $0.tick - start, bpm: $0.bpm, curve: $0.curve)
        }
        var isolated = Project(name: "Genesis Preview", tempo: project.tempoMap.bpm(at: start),
                               tempoChanges: laterTempos, timeSignature: signature,
                               master: MixerStrip(volumeDB: -6), context: project.context)
        var taken = project.tracks.map(\.name)
        var commands: [Command] = []
        var details = ["\(context.title) · \(dna.density.title) · \(dna.bars) bars · starting at bar \(meter.bar(at: start) + 1)",
                       score.chords.map(\.name).joined(separator: " · ")]
        if project.context.scale == .chromatic { details.append("This result uses the displayed key; the song's key stays unchanged.") }
        for part in parts {
            let notes = score.events(part).map { Note(pitch: $0.pitch, velocity: $0.velocity, start: $0.start, length: $0.length) }
            let track = TrackID(), clip = ClipID(), placement = PlacementID()
            let name = Names.unique("Genesis \(part.title)", taken: taken)
            taken.append(name)
            let tone = sound?.tone(for: part)
            let instrument: Command = tone.map { .setInstrumentSound(track, preset: $0.preset, values: $0.values) }
                ?? .loadInstrumentPreset(track, name: preset(for: part))
            let common: [Command] = [
                .addTrack(id: track, name: name, kind: .instrument, index: nil),
                instrument,
                .setVolume(.track(track), db: level(for: part)),
                .createClip(track: track, id: clip, name: "Genesis", length: length),
                .addNotes(clip, notes),
            ]
            commands += common + [.placeClip(track: track, id: placement, clip: clip, start: start)]
            for command in common + [.placeClip(track: track, id: placement, clip: clip, start: 0)] {
                try command.apply(to: &isolated)
            }
            details.append("\(name): \(notes.count) MIDI notes, \(tone?.preset ?? preset(for: part))")
        }
        let title = parts.count == 1 ? "Genesis \(parts[0].title)" : "Genesis"
        let edit = try CreativeSongTool.Preview(commands, title: title, detail: details.joined(separator: "\n"), store: store)
        return Proposal(edit: edit, isolatedSong: isolated, score: score, parts: parts)
    }
}
